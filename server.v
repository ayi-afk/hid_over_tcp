module main

import net
import os
import sync
import time
import vinput

// Client shown in the GUI table
struct Client {
	id    int
	name  string
	addr  string
	since time.Time
mut:
	cmds   u64
	kick   bool
	warned map[string]bool
}

@[heap]
struct App {
mut:
	mu            &sync.Mutex = sync.new_mutex()
	cfg           Config
	cfg_path      string
	net_gen       int // port/bind/token change -> restart listener and disconnect clients
	clients       map[int]&Client
	clients_ver   int
	next_id       int = 1
	logs          []string
	log_total     int
	log_path      string
	listen_status string
	listening     bool
	quit          bool
	driver_note   string
	driver_busy   bool
	engine        &Engine = unsafe { nil }
	gui           Gui
	self_conn     &net.TcpConn = unsafe { nil }
	self_gen      int = -1
}

fn (mut app App) log(msg string) {
	line := '${time.now().hhmmss()}  ${msg}'
	app.mu.lock()
	app.logs << line
	app.log_total++
	if app.logs.len > 1000 {
		app.logs.delete_many(0, app.logs.len - 1000)
	}
	if app.log_path != '' {
		mut f := os.open_append(app.log_path) or { os.File{} }
		f.writeln(line) or {}
		f.close()
	}
	app.mu.unlock()
}

fn (mut app App) bind_addr() (int, string) {
	app.mu.lock()
	defer {
		app.mu.unlock()
	}
	host := if app.cfg.localhost_only { '127.0.0.1' } else { '0.0.0.0' }
	return app.net_gen, '${host}:${app.cfg.port}'
}

fn (mut app App) set_listen_status(ok bool, s string) {
	app.mu.lock()
	app.listening = ok
	app.listen_status = s
	app.mu.unlock()
}

// alive: whether the connection (id=0 -> not registered yet) may keep running
fn (mut app App) alive(gen int, id int) bool {
	app.mu.lock()
	defer {
		app.mu.unlock()
	}
	if app.quit || gen != app.net_gen {
		return false
	}
	if id > 0 {
		if c := app.clients[id] {
			return !c.kick
		}
		return false
	}
	return true
}

fn (mut app App) token_bytes() []u8 {
	app.mu.lock()
	t := app.cfg.token
	app.mu.unlock()
	return vinput.parse_uuid(t) or { []u8{len: 16} }
}

fn (mut app App) localhost_only() bool {
	app.mu.lock()
	defer {
		app.mu.unlock()
	}
	return app.cfg.localhost_only
}

fn is_loopback(addr string) bool {
	return addr.starts_with('127.') || addr.starts_with('[::1]') || addr.starts_with('::1')
		|| addr.starts_with('[::ffff:127.')
}

fn is_timeout(err IError) bool {
	return err.code() == net.err_timed_out_code
}

// ---------------------------------------------------------------------------
// Listen loop - restarts when the port / localhost / token changes
// ---------------------------------------------------------------------------

fn (mut app App) server_loop() {
	mut gen := -1
	mut listener := &net.TcpListener(unsafe { nil })
	for {
		app.mu.lock()
		quit := app.quit
		app.mu.unlock()
		if quit {
			break
		}
		cur_gen, addr := app.bind_addr()
		if cur_gen != gen || listener == unsafe { nil } {
			if listener != unsafe { nil } {
				listener.close() or {}
				listener = unsafe { nil }
			}
			gen = cur_gen
			listener = net.listen_tcp(.ip, addr) or {
				app.set_listen_status(false, 'ERROR listening on ${addr}: ${err.msg()}')
				app.log('Cannot listen on ${addr}: ${err.msg()} (retrying in 3 s)')
				time.sleep(3 * time.second)
				unsafe {
					listener = nil
				}
				continue
			}
			listener.set_accept_timeout(250 * time.millisecond)
			app.set_listen_status(true, 'Listening: ${addr}')
			app.log('Listening on ${addr}')
		}
		mut conn := listener.accept() or { continue }
		spawn app.handle_conn(mut conn, gen)
	}
	if listener != unsafe { nil } {
		listener.close() or {}
	}
}

// ---------------------------------------------------------------------------
// Handling a single client
// ---------------------------------------------------------------------------

fn (mut app App) handle_conn(mut conn net.TcpConn, gen int) {
	defer {
		conn.close() or {}
	}
	peer := conn.peer_addr() or { net.Addr{} }
	addr := peer.str()
	if app.localhost_only() && !is_loopback(addr) {
		app.log('Rejected ${addr}: localhost-only mode')
		return
	}
	conn.set_read_timeout(200 * time.millisecond)
	conn.set_write_timeout(2 * time.second)
	mut buf := []u8{cap: 8192}
	mut tmp := []u8{len: 4096}

	// --- handshake: [N<32][name][16 B UUID] ---
	deadline := now_ms() + 5000
	mut name := ''
	for {
		st, nm, tok, used := vinput.decode_hello(buf)
		if st == .ok {
			if !vinput.tokens_equal(tok, app.token_bytes()) {
				app.log('Rejected ${addr} ("${clean_name(nm)}"): bad token')
				conn.write([vinput.auth_fail]) or {}
				return
			}
			name = clean_name(nm)
			buf.delete_many(0, used)
			break
		}
		if st == .invalid {
			app.log('Rejected ${addr}: bad header (name length must be 1..31)')
			conn.write([vinput.auth_fail]) or {}
			return
		}
		if now_ms() > deadline {
			app.log('Rejected ${addr}: no handshake within 5 s')
			return
		}
		if !app.alive(gen, 0) {
			return
		}
		n := conn.read(mut tmp) or {
			if is_timeout(err) {
				continue
			}
			return
		}
		buf << tmp[..n]
	}

	// --- registration ---
	app.mu.lock()
	id := app.next_id
	app.next_id++
	app.clients[id] = &Client{
		id:    id
		name:  name
		addr:  addr
		since: time.now()
	}
	app.clients_ver++
	app.mu.unlock()
	conn.write([vinput.auth_ok]) or {}
	app.log('Connected #${id} "${name}" from ${addr}')
	mut reason := 'disconnected'

	// --- command stream ---
	outer: for {
		mut done := 0
		for {
			st, cmd, used := vinput.decode(buf[done..])
			if st == .need_more {
				break
			}
			if st == .invalid {
				reason = 'invalid data in stream (0x${buf[done]:02X} 0x${buf[done + 1]:02X})'
				break outer
			}
			done += used
			if !app.exec(cmd, id, gen, mut conn) {
				reason = 'kicked / server restart'
				break outer
			}
		}
		if done > 0 {
			buf.delete_many(0, done)
		}
		if !app.alive(gen, id) {
			reason = 'kicked / server restart'
			break
		}
		n := conn.read(mut tmp) or {
			if is_timeout(err) {
				continue
			}
			break
		}
		buf << tmp[..n]
	}

	// --- cleanup: release this client's keys ---
	released := app.engine.release_owner(id)
	app.mu.lock()
	app.clients.delete(id)
	app.clients_ver++
	app.mu.unlock()
	mut extra := ''
	if released.len > 0 {
		extra = ', released: ' + released.map(vinput.key_name(it)).join(' ')
	}
	app.log('Disconnected #${id} "${name}" (${reason}${extra})')
}

fn clean_name(s string) string {
	mut out := []u8{}
	for c in s.bytes() {
		out << if c < 0x20 || c == 0x7f { `?` } else { c }
	}
	return out.bytestr()
}

// sleep_alive: sleeps in 50 ms chunks, aborts when the client is kicked
fn (mut app App) sleep_alive(ms int, gen int, id int) bool {
	mut left := ms
	for left > 0 {
		step := if left > 50 { 50 } else { left }
		time.sleep(step * time.millisecond)
		left -= step
		if !app.alive(gen, id) {
			return false
		}
	}
	return true
}

fn (mut app App) exec(cmd vinput.Cmd, id int, gen int, mut conn net.TcpConn) bool {
	app.mu.lock()
	if mut c := app.clients[id] {
		c.cmds++
	}
	app.mu.unlock()
	mut sent := true
	match cmd.kind {
		.press {
			sent = app.engine.button(cmd.code, true, id)
		}
		.release {
			sent = app.engine.button(cmd.code, false, id)
		}
		.tap {
			// no waiting: release_loop does the release, the next command runs immediately
			sent = app.engine.tap(cmd.code, cmd.ms, id)
		}
		.release_all {
			n := app.engine.release_all()
			app.log('#${id}: RELEASE_ALL (released ${n})')
		}
		.mouse_move {
			sent = app.engine.mouse_move(cmd.x, cmd.y)
		}
		.wheel {
			sent = app.engine.wheel(cmd.x, false)
		}
		.hwheel {
			sent = app.engine.wheel(cmd.x, true)
		}
		.sleep {
			return app.sleep_alive(cmd.ms, gen, id)
		}
		.ping {
			conn.write(vinput.enc_ping()) or {}
		}
	}
	if !sent {
		app.warn_unsent(id, cmd)
	}
	return true
}

// warn_unsent: one-time (per client and code) log entry when an event cannot be sent
fn (mut app App) warn_unsent(id int, cmd vinput.Cmd) {
	key := if cmd.kind in [.press, .release, .tap] { 'key:${cmd.code}' } else { '${cmd.kind}' }
	app.mu.lock()
	mut first := false
	if mut c := app.clients[id] {
		if key !in c.warned {
			c.warned[key] = true
			first = true
		}
	}
	app.mu.unlock()
	if first {
		what := if cmd.kind in [.press, .release, .tap] { vinput.key_name(cmd.code) } else { '${cmd.kind}' }
		app.log('#${id}: NOT sent ${what} - ${app.engine.description()}')
	}
}

// ---------------------------------------------------------------------------
// Watchdog: releases keys held longer than the limit (default 60 s)
// ---------------------------------------------------------------------------

// release_loop: releases tap keys at their scheduled time (every ~1 ms)
fn (mut app App) release_loop() {
	for {
		app.mu.lock()
		quit := app.quit
		app.mu.unlock()
		if quit {
			break
		}
		app.engine.release_due()
		time.sleep(time.millisecond)
	}
}

fn (mut app App) watchdog_loop() {
	for {
		app.mu.lock()
		quit := app.quit
		max_ms := i64(app.cfg.max_hold_sec) * 1000
		app.mu.unlock()
		if quit {
			break
		}
		for h in app.engine.expire(max_ms) {
			who := if h.owner == 0 { 'GUI' } else { '#${h.owner}' }
			app.log('Watchdog: ${vinput.key_name(u8(h.since))} (${who}) held > ${max_ms / 1000} s - released')
		}
		time.sleep(100 * time.millisecond)
	}
}

// ---------------------------------------------------------------------------
// "Send to self": the GUI connects as a regular TCP client (name "self-test")
// ---------------------------------------------------------------------------

fn (mut app App) self_send(data []u8) ! {
	app.mu.lock()
	gen := app.net_gen
	port := app.cfg.port
	mut registered := false
	for _, c in app.clients {
		if c.name == 'self-test' && is_loopback(c.addr) {
			registered = true
		}
	}
	app.mu.unlock()
	if app.self_conn != unsafe { nil } && app.self_gen == gen && registered {
		app.self_conn.write(data) or {
			app.self_close()
			return app.self_send(data)
		}
		return
	}
	app.self_close()
	mut c := net.dial_tcp('127.0.0.1:${port}') or {
		return error('cannot connect to 127.0.0.1:${port}: ${err.msg()}')
	}
	c.set_read_timeout(2 * time.second)
	c.write(vinput.enc_hello('self-test', app.token_bytes())!)!
	mut ans := []u8{len: 1}
	n := c.read(mut ans) or {
		c.close() or {}
		return error('no response from server')
	}
	if n != 1 || ans[0] != vinput.auth_ok {
		c.close() or {}
		return error('server rejected the token')
	}
	app.self_conn = c
	app.self_gen = gen
	app.self_conn.write(data)!
}

fn (mut app App) self_close() {
	if app.self_conn != unsafe { nil } {
		app.self_conn.close() or {}
		app.self_conn = unsafe { nil }
	}
}
