module vinput

import strconv

// Key names -> Windows Virtual-Key codes. Used by the client and the GUI test panel.
const key_names = {
	'LBUTTON':     u8(0x01)
	'LMB':         u8(0x01)
	'RBUTTON':     u8(0x02)
	'RMB':         u8(0x02)
	'MBUTTON':     u8(0x04)
	'MMB':         u8(0x04)
	'XBUTTON1':    u8(0x05)
	'MB4':         u8(0x05)
	'XBUTTON2':    u8(0x06)
	'MB5':         u8(0x06)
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

// key_code: "A", "7", "F5", "NUM3", "SPACE", "LBUTTON", "65", "0x41" -> VK code
pub fn key_code(s string) !u8 {
	t := s.trim_space().to_upper()
	if t.len == 0 {
		return error('empty key code')
	}
	if t.starts_with('0X') {
		v := strconv.parse_uint(t[2..], 16, 8) or { return error('bad hex code: ${s}') }
		return u8(v)
	}
	if t.len == 1 && ((t[0] >= `A` && t[0] <= `Z`) || (t[0] >= `0` && t[0] <= `9`)) {
		return t[0]
	}
	if t.len > 1 && t.bytes().all(it >= `0` && it <= `9`) {
		v := strconv.parse_uint(t, 10, 8) or { return error('code out of range 0..255: ${s}') }
		return u8(v)
	}
	if t.len >= 2 && t[0] == `F` && t[1..].bytes().all(it >= `0` && it <= `9`) {
		n := t[1..].int()
		if n >= 1 && n <= 24 {
			return u8(0x70 + n - 1)
		}
	}
	if t.starts_with('NUM') && t.len == 4 && t[3] >= `0` && t[3] <= `9` {
		return u8(0x60 + int(t[3] - `0`))
	}
	if c := key_names[t] {
		return c
	}
	return error('unknown key: ${s}')
}

pub fn is_mouse_button(code u8) bool {
	return code in [u8(0x01), 0x02, 0x04, 0x05, 0x06]
}

// key_name: VK code -> readable name (for logs)
pub fn key_name(code u8) string {
	if (code >= `A` && code <= `Z`) || (code >= `0` && code <= `9`) {
		return code.ascii_str()
	}
	if code >= 0x70 && code <= 0x87 {
		return 'F${int(code) - 0x6F}'
	}
	if code >= 0x60 && code <= 0x69 {
		return 'NUM${int(code) - 0x60}'
	}
	for name, c in key_names {
		if c == code {
			return name
		}
	}
	return '0x${code:02X}'
}
