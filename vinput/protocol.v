// TCP protocol of the virtual keyboard/mouse.
//
// 1. Handshake (client -> server), right after connecting:
//      [N: 1 byte, 1..31][name: N bytes UTF-8][token: 16 bytes UUID]
//    The server answers with a single byte: 0x01 = OK, 0x00 = rejected (and closes the connection).
//
// 2. Command stream: 16-bit big-endian words [hi][lo], lo = key/button code
//    (Windows Virtual-Key, 0x01..0xFE; 0x01/0x02/0x04/0x05/0x06 are mouse buttons).
//
//    hi = 0b0000000P  P=1 press, P=0 release
//    hi = 0b10DDDDDD  short tap: press, hold D*10 ms (0..630 ms), release
//    hi = 0x40        extended command, lo = opcode (see ext_*), followed by optional arguments:
//                       0x00  release_all  (no arguments)
//                       0x01  mouse_move   i16 dx, i16 dy
//                       0x02  wheel        i16 delta (120 = one notch)
//                       0x03  hwheel       i16 delta
//                       0x04  sleep        u16 ms
//                       0x05  ping         the server replies with 0x40 0x05
//                       0x06  long tap     [40 06][u16 ms][00][code], up to 65535 ms
//
//    Taps (short and long) do NOT block the stream: the key is pressed immediately and the
//    release is scheduled by the server, so the next command executes right away. Only
//    sleep (0x04) pauses the processing of this client's later commands (a server-side sleep).
module vinput

pub const default_port = 28700
pub const name_max_len = 31
pub const token_len = 16
pub const auth_ok = u8(0x01)
pub const auth_fail = u8(0x00)
pub const tap_max_ms = 630

// opcodes of extended commands (hi = 0x40)
pub const ext_release_all = u8(0x00) // no arguments
pub const ext_mouse_move = u8(0x01) // i16 dx, i16 dy
pub const ext_wheel = u8(0x02) // i16 delta (120 = one notch)
pub const ext_hwheel = u8(0x03) // i16 delta
pub const ext_sleep = u8(0x04) // u16 ms - pauses processing of this client's stream
pub const ext_ping = u8(0x05) // the server replies with 2 bytes: 0x40 0x05
pub const ext_tap_long = u8(0x06) // u16 ms, 0x00, code: tap of up to 65535 ms (does not block)

pub enum CmdKind {
	press
	release
	tap
	release_all
	mouse_move
	wheel
	hwheel
	sleep
	ping
}

pub struct Cmd {
pub:
	kind CmdKind
	code u8
	ms   int
	x    int
	y    int
}

pub enum DecodeStatus {
	ok
	need_more
	invalid
}

fn be_i16(b []u8, at int) int {
	return int(i16(u16(b[at]) << 8 | u16(b[at + 1])))
}

fn be_u16(b []u8, at int) int {
	return int(u16(b[at]) << 8 | u16(b[at + 1]))
}

// decode decodes one command from the start of the buffer.
// Returns the status, the command and the number of bytes consumed (0 for need_more/invalid).
pub fn decode(buf []u8) (DecodeStatus, Cmd, int) {
	if buf.len < 2 {
		return DecodeStatus.need_more, Cmd{}, 0
	}
	hi := buf[0]
	lo := buf[1]
	if hi & 0x80 != 0 {
		if hi & 0x40 != 0 {
			return DecodeStatus.invalid, Cmd{}, 0
		}
		return DecodeStatus.ok, Cmd{
			kind: .tap
			code: lo
			ms:   int(hi & 0x3f) * 10
		}, 2
	}
	if hi == 0x40 {
		match lo {
			ext_release_all {
				return DecodeStatus.ok, Cmd{
					kind: .release_all
				}, 2
			}
			ext_mouse_move {
				if buf.len < 6 {
					return DecodeStatus.need_more, Cmd{}, 0
				}
				return DecodeStatus.ok, Cmd{
					kind: .mouse_move
					x:    be_i16(buf, 2)
					y:    be_i16(buf, 4)
				}, 6
			}
			ext_wheel, ext_hwheel {
				if buf.len < 4 {
					return DecodeStatus.need_more, Cmd{}, 0
				}
				return DecodeStatus.ok, Cmd{
					kind: if lo == ext_wheel { CmdKind.wheel } else { CmdKind.hwheel }
					x:    be_i16(buf, 2)
				}, 4
			}
			ext_sleep {
				if buf.len < 4 {
					return DecodeStatus.need_more, Cmd{}, 0
				}
				return DecodeStatus.ok, Cmd{
					kind: .sleep
					ms:   be_u16(buf, 2)
				}, 4
			}
			ext_ping {
				return DecodeStatus.ok, Cmd{
					kind: .ping
				}, 2
			}
			ext_tap_long {
				if buf.len < 6 {
					return DecodeStatus.need_more, Cmd{}, 0
				}
				if buf[4] != 0 {
					return DecodeStatus.invalid, Cmd{}, 0
				}
				return DecodeStatus.ok, Cmd{
					kind: .tap
					code: buf[5]
					ms:   be_u16(buf, 2)
				}, 6
			}
			else {
				return DecodeStatus.invalid, Cmd{}, 0
			}
		}
	}
	if hi > 0x01 {
		return DecodeStatus.invalid, Cmd{}, 0
	}
	return DecodeStatus.ok, Cmd{
		kind: if hi == 0x01 { CmdKind.press } else { CmdKind.release }
		code: lo
	}, 2
}

// ---- encoding (for clients) ----

pub fn enc_press(code u8) []u8 {
	return [u8(0x01), code]
}

pub fn enc_release(code u8) []u8 {
	return [u8(0x00), code]
}

// enc_tap: up to 630 ms the short form (2 B, rounded to 10 ms),
// longer taps use the 0x40 0x06 command (6 B, 1 ms precision, max 65535 ms)
pub fn enc_tap(code u8, ms int) []u8 {
	if ms > tap_max_ms {
		mut b := [u8(0x40), ext_tap_long]
		put_u16(mut b, u16(if ms > 65535 { 65535 } else { ms }))
		b << u8(0)
		b << code
		return b
	}
	mut units := (ms + 5) / 10
	if units < 0 {
		units = 0
	}
	if units > 63 {
		units = 63
	}
	return [u8(0x80 | units), code]
}

fn clamp_i16(v int) u16 {
	mut x := v
	if x > 32767 {
		x = 32767
	}
	if x < -32768 {
		x = -32768
	}
	return u16(i16(x))
}

fn put_u16(mut b []u8, v u16) {
	b << u8(v >> 8)
	b << u8(v & 0xff)
}

pub fn enc_release_all() []u8 {
	return [u8(0x40), ext_release_all]
}

pub fn enc_mouse_move(dx int, dy int) []u8 {
	mut b := [u8(0x40), ext_mouse_move]
	put_u16(mut b, clamp_i16(dx))
	put_u16(mut b, clamp_i16(dy))
	return b
}

pub fn enc_wheel(delta int) []u8 {
	mut b := [u8(0x40), ext_wheel]
	put_u16(mut b, clamp_i16(delta))
	return b
}

pub fn enc_hwheel(delta int) []u8 {
	mut b := [u8(0x40), ext_hwheel]
	put_u16(mut b, clamp_i16(delta))
	return b
}

pub fn enc_sleep(ms int) []u8 {
	mut v := ms
	if v < 0 {
		v = 0
	}
	if v > 65535 {
		v = 65535
	}
	mut b := [u8(0x40), ext_sleep]
	put_u16(mut b, u16(v))
	return b
}

pub fn enc_ping() []u8 {
	return [u8(0x40), ext_ping]
}

// ---- handshake ----

pub fn enc_hello(name string, token []u8) ![]u8 {
	if name.len < 1 || name.len > name_max_len {
		return error('name must be 1..${name_max_len} bytes (got ${name.len})')
	}
	if token.len != token_len {
		return error('token must be 16 bytes')
	}
	mut b := []u8{cap: 1 + name.len + token_len}
	b << u8(name.len)
	b << name.bytes()
	b << token
	return b
}

// decode_hello: status, name, token (16 B), bytes consumed
pub fn decode_hello(buf []u8) (DecodeStatus, string, []u8, int) {
	if buf.len < 1 {
		return DecodeStatus.need_more, '', []u8{}, 0
	}
	n := int(buf[0])
	if n < 1 || n > name_max_len {
		return DecodeStatus.invalid, '', []u8{}, 0
	}
	total := 1 + n + token_len
	if buf.len < total {
		return DecodeStatus.need_more, '', []u8{}, 0
	}
	name := buf[1..1 + n].bytestr()
	token := buf[1 + n..total].clone()
	return DecodeStatus.ok, name, token, total
}

// parse_uuid: "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx" (optionally in {}) -> 16 bytes
pub fn parse_uuid(s string) ![]u8 {
	hex := s.trim_space().trim('{}').replace('-', '').to_lower()
	if hex.len != 32 {
		return error('UUID must have 32 hex digits')
	}
	mut out := []u8{len: 16}
	for i in 0 .. 16 {
		h := hex_val(hex[i * 2]) or { return error('invalid character in UUID') }
		l := hex_val(hex[i * 2 + 1]) or { return error('invalid character in UUID') }
		out[i] = (h << 4) | l
	}
	return out
}

fn hex_val(c u8) ?u8 {
	if c >= `0` && c <= `9` {
		return c - u8(`0`)
	}
	if c >= `a` && c <= `f` {
		return c - u8(`a`) + 10
	}
	return none
}

pub fn uuid_str(b []u8) string {
	h := b.hex()
	return '${h[0..8]}-${h[8..12]}-${h[12..16]}-${h[16..20]}-${h[20..32]}'
}

// tokens_equal - constant-time comparison
pub fn tokens_equal(a []u8, b []u8) bool {
	if a.len != b.len {
		return false
	}
	mut d := u8(0)
	for i in 0 .. a.len {
		d |= a[i] ^ b[i]
	}
	return d == 0
}
