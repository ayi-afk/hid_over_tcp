// GameSimulation - a single-file V client for the virtual keyboard/mouse server (TCP).
// Copy this file into your project and change `module lib` to your module name
// (e.g. `module main`), or import it as module `lib` from this repo.
//
// ASYNCHRONOUS, NOTHING WAITS FOR A SERVER RESPONSE:
//  - new() returns immediately; a background thread connects and does the handshake,
//  - every command goes into a queue and the method returns at once,
//  - the sender thread writes to the socket without waiting for the server,
//  - the reader thread receives the handshake answer and the pongs.
// You wait only when you call sync() / flush() yourself (or receive from a *_async() channel).
// Background errors (e.g. wrong token, dropped connection): last_error() and the on_error callback.
//
// Timing model: the server executes the commands of one client in order. Taps do NOT block
// that stream (a tap presses the key immediately and the server schedules the release), but
// pause() and type_text() use server-side sleeps, which delay all later commands of this client.
//
// Usage:
//   mut g := GameSimulation.new('127.0.0.1', 28700, 'bot-1', 'f968c9a0-9908-47ab-9aac-650097c23a75')!
//   defer { g.close() }
//   g.on_error = fn (msg string) { eprintln(msg) }   // optional
//   g.tap('A', 50)!               // press A for 50 ms (returns immediately)
//   g.press('LSHIFT')!            // hold
//   g.tap('W', 1000)!             // taps do not block each other: W and S are down together,
//   g.tap('S', 500)!              // S is released after 0.5 s, W after 1 s (up to 65535 ms)
//   g.release('LSHIFT')!
//   g.combo(['LCTRL', 'C'], 30)!  // Ctrl+C
//   g.move(100, -20)!             // relative mouse move
//   g.left_click()!
//   g.wheel(-120)!                // wheel one notch down
//   g.type_text('Hello 123', 30)! // uses server-side pauses: delays later commands of this client
//   g.sync()!                     // BLOCKS: waits until the server has executed everything sent before
//   ch := g.sync_async()          // does NOT block: the result arrives on a channel
//   r := <-ch                     // ... when you need it (r.ok, r.err, r.elapsed)
//
// A key can be given by name ('A', '7', 'F5', 'NUM3', 'SPACE', 'LSHIFT', 'LBUTTON', '0x41')
// or by Virtual-Key code: u8(0x41).
module lib

import net
import sync
import time

// A key: a name or a Windows Virtual-Key code.
pub type GsKey = string | u8

// Result of sync/flush/connect performed on the background thread.
pub struct GsResult {
pub:
	ok      bool
	err     string
	elapsed time.Duration
}

enum GsJobKind {
	data
	ping
	flush
	reconnect
	stop
}

struct GsJob {
	kind  GsJobKind
	data  []u8
	reply chan GsResult
	start time.StopWatch
}

// a ping waiting for its pong (FIFO order)
struct GsPending {
	reply chan GsResult
	start time.StopWatch
	gen   int
}

@[heap]
pub struct GameSimulation {
pub:
	host string
	port int
	name string
pub mut:
	// on a dropped connection: reconnect and repeat the write (once)
	auto_reconnect bool = true
	// time limit for establishing the TCP connection and for writes
	timeout time.Duration = 3 * time.second
	// called from the background thread on an error (optional)
	on_error fn (msg string) = unsafe { nil }
mut:
	token       []u8
	conn        &net.TcpConn = unsafe { nil } // used only by the sender thread
	gen         int // connection number
	mu          &sync.Mutex = sync.new_mutex()
	batching    bool
	batch       []u8
	queue       chan GsJob
	worker      thread
	closed      bool
	authed      bool // the server accepted the token
	auth_failed bool // the server rejected the token - no reconnecting until connect()
	last_err    string
	pings       []GsPending
}

// ---------------------------------------------------------------------------
// connection
// ---------------------------------------------------------------------------

// new - returns IMMEDIATELY. A background thread connects; commands issued meanwhile wait in the queue.
// Fails only for bad arguments (name of 1..31 bytes, token in UUID format).
pub fn GameSimulation.new(host string, port int, name string, token string) !&GameSimulation {
	if name.len < 1 || name.len > 31 {
		return error('GameSimulation: name must be 1..31 bytes')
	}
	mut g := &GameSimulation{
		host:  host
		port:  port
		name:  name
		token: gs_parse_uuid(token)!
		queue: chan GsJob{cap: 4096}
	}
	g.worker = spawn g.run()
	g.enqueue(GsJob{
		kind: .reconnect
	})!
	return g
}

// connect - requests a (re)connection, after the commands already queued. Does not wait.
pub fn (mut g GameSimulation) connect() ! {
	g.enqueue(GsJob{
		kind: .reconnect
	})!
}

// close - sends what is left in the queue, stops the thread and closes the connection
pub fn (mut g GameSimulation) close() {
	g.mu.lock()
	if g.closed {
		g.mu.unlock()
		return
	}
	g.closed = true
	g.mu.unlock()
	g.queue <- GsJob{
		kind: .stop
	}
	g.worker.wait()
	g.queue.close()
}

// is_connected - connected and the server accepted the token
pub fn (mut g GameSimulation) is_connected() bool {
	g.mu.lock()
	defer {
		g.mu.unlock()
	}
	return g.authed
}

// last_error - the last error from the background thread ('' = none)
pub fn (mut g GameSimulation) last_error() string {
	g.mu.lock()
	defer {
		g.mu.unlock()
	}
	return g.last_err
}

// pending - how many jobs are waiting in the queue to be sent
pub fn (g &GameSimulation) pending() int {
	return int(g.queue.len)
}

// dial - connects and sends the handshake WITHOUT waiting for the answer (read_loop receives it)
fn (mut g GameSimulation) dial() ! {
	g.drop_conn()
	mut c := net.dial_tcp('${g.host}:${g.port}')!
	c.set_write_timeout(g.timeout)
	mut hello := []u8{cap: 1 + g.name.len + 16}
	hello << u8(g.name.len)
	hello << g.name.bytes()
	hello << g.token
	c.write(hello) or {
		c.close() or {}
		return err
	}
	g.mu.lock()
	g.gen++
	gen := g.gen
	g.auth_failed = false
	g.mu.unlock()
	g.conn = c
	spawn g.read_loop(c, gen)
}

fn (mut g GameSimulation) drop_conn() {
	if g.conn != unsafe { nil } {
		g.conn.close() or {}
		g.conn = unsafe { nil }
	}
	g.mu.lock()
	g.authed = false
	g.mu.unlock()
}

// read_loop - reader thread of one connection: the handshake answer, then the pongs
fn (mut g GameSimulation) read_loop(c &net.TcpConn, gen int) {
	mut conn := unsafe { c }
	conn.set_read_timeout(time.infinite)
	ans := gs_read_exact(mut conn, 1) or {
		g.fail_pings(gen, 'connection closed before the handshake')
		return
	}
	if ans[0] != 0x01 {
		g.mu.lock()
		g.auth_failed = true
		g.mu.unlock()
		g.report('GameSimulation: server rejected the connection (wrong token?)')
		g.fail_pings(gen, 'server rejected the token')
		return
	}
	g.mu.lock()
	g.authed = true
	g.mu.unlock()
	for {
		pong := gs_read_exact(mut conn, 2) or { break }
		if pong[0] != 0x40 || pong[1] != 0x05 {
			continue
		}
		g.mu.lock()
		if g.pings.len > 0 && g.pings[0].gen == gen {
			p := g.pings[0]
			g.pings.delete(0)
			g.mu.unlock()
			p.reply <- GsResult{
				ok:      true
				elapsed: p.start.elapsed()
			}
		} else {
			g.mu.unlock()
		}
	}
	g.fail_pings(gen, 'connection lost')
}

// fail_pings - pings sent over the given connection will no longer get a pong
fn (mut g GameSimulation) fail_pings(gen int, why string) {
	g.mu.lock()
	mut failed := []GsPending{}
	mut keep := []GsPending{}
	for p in g.pings {
		if p.gen == gen {
			failed << p
		} else {
			keep << p
		}
	}
	g.pings = keep
	g.mu.unlock()
	for p in failed {
		p.reply <- GsResult{
			err: 'GameSimulation.sync: ${why}'
		}
	}
}

// ---------------------------------------------------------------------------
// keys and buttons
// ---------------------------------------------------------------------------

// press - press and hold (the server releases it anyway after its own limit, 60 s by default)
pub fn (mut g GameSimulation) press(key GsKey) ! {
	g.send([u8(0x01), gs_key_code(key)!])!
}

pub fn (mut g GameSimulation) release(key GsKey) ! {
	g.send([u8(0x00), gs_key_code(key)!])!
}

// tap - press, hold for ms, release. Does NOT block later commands: the server presses the key
// immediately and schedules the release itself, so tap('W', 1000) followed by tap('S', 500)
// has both keys down at once (S is released first). Up to 630 ms the short command is used
// (10 ms steps), longer taps use 0x40 0x06 (up to 65535 ms).
pub fn (mut g GameSimulation) tap(key GsKey, ms int) ! {
	g.send(gs_tap_bytes(gs_key_code(key)!, ms))!
}

// combo - press all keys in order, hold for ms, release in reverse order (e.g. Ctrl+C).
// Does not block: every key is a tap, and each earlier key is held 10 ms longer per later key.
pub fn (mut g GameSimulation) combo(keys []GsKey, ms int) ! {
	mut codes := []u8{}
	for k in keys {
		codes << gs_key_code(k)!
	}
	mut b := []u8{}
	for i, c in codes {
		b << gs_tap_bytes(c, ms + (codes.len - 1 - i) * 10)
	}
	g.send(b)!
}

pub fn (mut g GameSimulation) click(button GsKey) ! {
	g.tap(button, 30)!
}

pub fn (mut g GameSimulation) left_click() ! {
	g.tap(u8(0x01), 30)!
}

pub fn (mut g GameSimulation) right_click() ! {
	g.tap(u8(0x02), 30)!
}

pub fn (mut g GameSimulation) middle_click() ! {
	g.tap(u8(0x04), 30)!
}

pub fn (mut g GameSimulation) double_click() ! {
	mut b := [u8(0x83), 0x01] // tap 30 ms
	b << gs_pause_bytes(60)
	b << [u8(0x83), 0x01]
	g.send(b)!
}

// release_all - release all keys and buttons (like RESET in the server window)
pub fn (mut g GameSimulation) release_all() ! {
	g.send([u8(0x40), 0x00])!
}

// type_text - types text (US layout): letters, digits, space, \n, \t and common punctuation.
// Characters go one by one (press, pause ms_per_key, release, pause 10 ms). The pauses are
// server-side sleeps, so they delay later commands of THIS client while typing - use a
// second client for parallel actions.
pub fn (mut g GameSimulation) type_text(text string, ms_per_key int) ! {
	mut b := []u8{}
	hold := if ms_per_key < 0 { 0 } else { ms_per_key }
	for ch in text {
		code, shift := gs_char_key(ch) or {
			return error('GameSimulation.type_text: unsupported character ${ch.ascii_str()}')
		}
		if shift {
			b << [u8(0x01), 0xA0]
		}
		b << [u8(0x01), code]
		b << gs_pause_bytes(hold)
		b << [u8(0x00), code]
		if shift {
			b << [u8(0x00), 0xA0]
		}
		b << gs_pause_bytes(10)
	}
	g.send(b)!
}

// ---------------------------------------------------------------------------
// mouse
// ---------------------------------------------------------------------------

// move - relative movement in pixels (large values are split into chunks)
pub fn (mut g GameSimulation) move(dx int, dy int) ! {
	mut b := []u8{}
	mut x := dx
	mut y := dy
	for {
		sx := gs_clamp16(x)
		sy := gs_clamp16(y)
		b << [u8(0x40), 0x01]
		b << gs_be16(sx)
		b << gs_be16(sy)
		x -= sx
		y -= sy
		if x == 0 && y == 0 {
			break
		}
	}
	g.send(b)!
}

// wheel - vertical wheel (120 = one notch up, -120 = down)
pub fn (mut g GameSimulation) wheel(delta int) ! {
	mut b := [u8(0x40), 0x02]
	b << gs_be16(gs_clamp16(delta))
	g.send(b)!
}

// hwheel - horizontal wheel
pub fn (mut g GameSimulation) hwheel(delta int) ! {
	mut b := [u8(0x40), 0x03]
	b << gs_be16(gs_clamp16(delta))
	g.send(b)!
}

// ---------------------------------------------------------------------------
// time and synchronization
// ---------------------------------------------------------------------------

// pause - a SERVER-SIDE sleep: later commands of this client execute later (does not block your program)
pub fn (mut g GameSimulation) pause(ms int) ! {
	g.send(gs_pause_bytes(ms))!
}

// sync - BLOCKS until the server has executed everything sent before (including pauses;
// the releases of earlier taps are scheduled by the server and are not waited for).
// Returns the waiting time.
pub fn (mut g GameSimulation) sync() !time.Duration {
	r := <-g.sync_async()
	if !r.ok {
		return error(r.err)
	}
	return r.elapsed
}

// sync_async - does NOT block. Returns a channel that receives the result once the server has
// executed everything sent before:  ch := g.sync_async() ... r := <-ch
pub fn (mut g GameSimulation) sync_async() chan GsResult {
	return g.request(.ping) or { gs_failed(err.msg()) }
}

// flush - BLOCKS until the queue has been written to the socket (without waiting for execution)
pub fn (mut g GameSimulation) flush() ! {
	r := <-g.flush_async()
	if !r.ok {
		return error(r.err)
	}
}

pub fn (mut g GameSimulation) flush_async() chan GsResult {
	return g.request(.flush) or { gs_failed(err.msg()) }
}

// begin_batch / end_batch - commands are collected in a buffer and enter the queue as one
// chunk (the server receives them in a single write)
pub fn (mut g GameSimulation) begin_batch() {
	g.mu.lock()
	g.batching = true
	g.batch.clear()
	g.mu.unlock()
}

pub fn (mut g GameSimulation) end_batch() ! {
	g.mu.lock()
	g.batching = false
	data := g.batch.clone()
	g.batch.clear()
	g.mu.unlock()
	if data.len > 0 {
		g.enqueue(GsJob{
			kind: .data
			data: data
		})!
	}
}

// send_raw - raw protocol bytes
pub fn (mut g GameSimulation) send_raw(data []u8) ! {
	g.send(data)!
}

// ---------------------------------------------------------------------------
// internals: the queue and the sender thread
// ---------------------------------------------------------------------------

fn (mut g GameSimulation) send(data []u8) ! {
	g.mu.lock()
	if g.batching {
		g.batch << data
		g.mu.unlock()
		return
	}
	g.mu.unlock()
	g.enqueue(GsJob{
		kind: .data
		data: data
	})!
}

fn (mut g GameSimulation) enqueue(job GsJob) ! {
	g.mu.lock()
	closed := g.closed
	g.mu.unlock()
	if closed {
		return error('GameSimulation: client closed')
	}
	g.queue <- job // waits when the queue is full (4096 jobs)
}

fn (mut g GameSimulation) request(kind GsJobKind) !chan GsResult {
	reply := chan GsResult{cap: 1}
	g.enqueue(GsJob{
		kind:  kind
		reply: reply
		start: time.new_stopwatch()
	})!
	return reply
}

fn gs_failed(msg string) chan GsResult {
	ch := chan GsResult{cap: 1}
	ch <- GsResult{
		err: msg
	}
	return ch
}

// run - background thread: takes jobs off the queue and sends them in order
fn (mut g GameSimulation) run() {
	for {
		job := <-g.queue or { break }
		match job.kind {
			.stop {
				break
			}
			.data {
				g.write_bg(job.data) or {
					// after the token is rejected, commands are dropped silently (the error is reported once)
					if !g.token_rejected() {
						g.report(err.msg())
					}
				}
			}
			.flush {
				job.reply <- GsResult{
					ok:      true
					elapsed: job.start.elapsed()
				}
			}
			.ping {
				// register the wait for the pong and move on at once - read_loop receives the pong
				g.ensure_conn() or {
					if !g.token_rejected() {
						g.report(err.msg())
					}
					job.reply <- GsResult{
						err: 'GameSimulation.sync: ${err.msg()}'
					}
					continue
				}
				g.mu.lock()
				g.pings << GsPending{
					reply: job.reply
					start: job.start
					gen:   g.gen
				}
				gen := g.gen
				g.mu.unlock()
				g.write_bg([u8(0x40), 0x05]) or {
					g.report(err.msg())
					g.fail_pings(gen, err.msg())
				}
			}
			.reconnect {
				g.dial() or { g.report('GameSimulation: cannot connect: ${err.msg()}') }
			}
		}
	}
	g.drop_conn()
}

fn (mut g GameSimulation) token_rejected() bool {
	g.mu.lock()
	defer {
		g.mu.unlock()
	}
	return g.auth_failed
}

fn (mut g GameSimulation) ensure_conn() ! {
	if g.conn != unsafe { nil } {
		return
	}
	g.mu.lock()
	auth_failed := g.auth_failed
	g.mu.unlock()
	if auth_failed {
		return error('GameSimulation: server rejected the token - fix the token and call connect()')
	}
	if !g.auto_reconnect {
		return error('GameSimulation: not connected')
	}
	g.dial()!
}

fn (mut g GameSimulation) write_bg(data []u8) ! {
	g.ensure_conn()!
	g.conn.write(data) or {
		g.drop_conn()
		g.ensure_conn()!
		g.conn.write(data)!
	}
}

fn (mut g GameSimulation) report(msg string) {
	g.mu.lock()
	g.last_err = msg
	cb := g.on_error
	g.mu.unlock()
	if cb != unsafe { nil } {
		cb(msg)
	}
}

fn gs_read_exact(mut c net.TcpConn, n int) ![]u8 {
	mut out := []u8{}
	for out.len < n {
		mut buf := []u8{len: n - out.len}
		got := c.read(mut buf) or { return err }
		if got <= 0 {
			return error('connection closed')
		}
		out << buf[..got]
	}
	return out
}

// gs_tap_bytes: up to 630 ms [0x80|ms/10][code], longer [0x40 0x06][u16 ms][0x00][code]
fn gs_tap_bytes(code u8, ms int) []u8 {
	if ms <= 630 {
		units := if ms < 0 { 0 } else { (ms + 5) / 10 }
		return [u8(0x80 | units), code]
	}
	mut b := [u8(0x40), 0x06]
	b << gs_be16(if ms > 65535 { 65535 } else { ms })
	b << [u8(0x00), code]
	return b
}

fn gs_pause_bytes(ms int) []u8 {
	mut b := []u8{}
	mut left := if ms < 0 { 0 } else { ms }
	for left > 0 {
		step := if left > 65535 { 65535 } else { left }
		b << [u8(0x40), 0x04]
		b << gs_be16(step)
		left -= step
	}
	return b
}

fn gs_clamp16(v int) int {
	return if v > 32767 {
		32767
	} else if v < -32768 {
		-32768
	} else {
		v
	}
}

fn gs_be16(v int) []u8 {
	u := u16(i16(v))
	return [u8(u >> 8), u8(u & 0xff)]
}

fn gs_parse_uuid(s string) ![]u8 {
	h := s.trim_space().trim('{}').replace('-', '').to_lower()
	if h.len != 32 {
		return error('GameSimulation: token must be a UUID (32 hex digits)')
	}
	mut out := []u8{len: 16}
	for i in 0 .. 16 {
		out[i] = u8(h[i * 2..i * 2 + 2].parse_uint(16, 8) or {
			return error('GameSimulation: invalid character in token')
		})
	}
	return out
}

const gs_key_names = {
	'LBUTTON':     u8(0x01)
	'RBUTTON':     u8(0x02)
	'MBUTTON':     u8(0x04)
	'XBUTTON1':    u8(0x05)
	'XBUTTON2':    u8(0x06)
	'BACKSPACE':   u8(0x08)
	'TAB':         u8(0x09)
	'ENTER':       u8(0x0D)
	'SHIFT':       u8(0x10)
	'CTRL':        u8(0x11)
	'ALT':         u8(0x12)
	'PAUSE':       u8(0x13)
	'CAPSLOCK':    u8(0x14)
	'ESC':         u8(0x1B)
	'SPACE':       u8(0x20)
	'PAGEUP':      u8(0x21)
	'PAGEDOWN':    u8(0x22)
	'END':         u8(0x23)
	'HOME':        u8(0x24)
	'LEFT':        u8(0x25)
	'UP':          u8(0x26)
	'RIGHT':       u8(0x27)
	'DOWN':        u8(0x28)
	'PRINTSCREEN': u8(0x2C)
	'INSERT':      u8(0x2D)
	'DELETE':      u8(0x2E)
	'LWIN':        u8(0x5B)
	'RWIN':        u8(0x5C)
	'APPS':        u8(0x5D)
	'MULTIPLY':    u8(0x6A)
	'ADD':         u8(0x6B)
	'SUBTRACT':    u8(0x6D)
	'DECIMAL':     u8(0x6E)
	'DIVIDE':      u8(0x6F)
	'NUMLOCK':     u8(0x90)
	'SCROLLLOCK':  u8(0x91)
	'LSHIFT':      u8(0xA0)
	'RSHIFT':      u8(0xA1)
	'LCTRL':       u8(0xA2)
	'RCTRL':       u8(0xA3)
	'LALT':        u8(0xA4)
	'RALT':        u8(0xA5)
	'SEMICOLON':   u8(0xBA)
	'EQUALS':      u8(0xBB)
	'COMMA':       u8(0xBC)
	'MINUS':       u8(0xBD)
	'PERIOD':      u8(0xBE)
	'SLASH':       u8(0xBF)
	'GRAVE':       u8(0xC0)
	'LBRACKET':    u8(0xDB)
	'BACKSLASH':   u8(0xDC)
	'RBRACKET':    u8(0xDD)
	'QUOTE':       u8(0xDE)
}

// gs_key_code: name or code -> Virtual-Key code
pub fn gs_key_code(key GsKey) !u8 {
	match key {
		u8 {
			return key
		}
		string {
			t := key.trim_space().to_upper()
			if t.len == 1 && ((t[0] >= `A` && t[0] <= `Z`) || (t[0] >= `0` && t[0] <= `9`)) {
				return t[0]
			}
			if t.starts_with('0X') {
				return u8(t[2..].parse_uint(16, 8) or { return error('bad code: ${key}') })
			}
			if t.len >= 2 && t[0] == `F` && t[1..].bytes().all(it >= `0` && it <= `9`) {
				n := t[1..].int()
				if n >= 1 && n <= 24 {
					return u8(0x6F + n)
				}
			}
			if t.len == 4 && t.starts_with('NUM') && t[3] >= `0` && t[3] <= `9` {
				return u8(0x60 + int(t[3] - `0`))
			}
			if c := gs_key_names[t] {
				return c
			}
			return error('GameSimulation: unknown key "${key}"')
		}
	}
}

const gs_shifted = {
	`!`: u8(0x31)
	`@`: u8(0x32)
	`#`: u8(0x33)
	`$`: u8(0x34)
	`%`: u8(0x35)
	`^`: u8(0x36)
	`&`: u8(0x37)
	`*`: u8(0x38)
	`(`: u8(0x39)
	`)`: u8(0x30)
	`_`: u8(0xBD)
	`+`: u8(0xBB)
	`{`: u8(0xDB)
	`}`: u8(0xDD)
	`|`: u8(0xDC)
	`:`: u8(0xBA)
	`"`: u8(0xDE)
	`<`: u8(0xBC)
	`>`: u8(0xBE)
	`?`: u8(0xBF)
	`~`: u8(0xC0)
}

const gs_plain = {
	` `:  u8(0x20)
	`\n`: u8(0x0D)
	`\t`: u8(0x09)
	`-`:  u8(0xBD)
	`=`:  u8(0xBB)
	`[`:  u8(0xDB)
	`]`:  u8(0xDD)
	`\\`: u8(0xDC)
	`;`:  u8(0xBA)
	`'`:  u8(0xDE)
	`,`:  u8(0xBC)
	`.`:  u8(0xBE)
	`/`:  u8(0xBF)
	`\``: u8(0xC0)
}

// gs_char_key: character -> (VK code, whether Shift is needed), US layout
fn gs_char_key(ch u8) ?(u8, bool) {
	if ch >= `a` && ch <= `z` {
		return ch - 32, false
	}
	if ch >= `A` && ch <= `Z` {
		return ch, true
	}
	if ch >= `0` && ch <= `9` {
		return ch, false
	}
	if c := gs_plain[rune(ch)] {
		return c, false
	}
	if c := gs_shifted[rune(ch)] {
		return c, true
	}
	return none
}
