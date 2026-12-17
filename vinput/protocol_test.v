module vinput

fn test_press_release() {
	st, c, n := decode([u8(0x01), 0x41])
	assert st == .ok && c.kind == .press && c.code == 0x41 && n == 2
	st2, c2, _ := decode([u8(0x00), 0x02])
	assert st2 == .ok && c2.kind == .release && c2.code == 0x02
}

fn test_tap() {
	st, c, n := decode(enc_tap(0x20, 120))
	assert st == .ok && c.kind == .tap && c.code == 0x20 && c.ms == 120 && n == 2
	_, c3, _ := decode([u8(0xBF), 0x41])
	assert c3.ms == 630
}

fn test_tap_long() {
	b := enc_tap(0x57, 5000)
	assert b == [u8(0x40), 0x06, 0x13, 0x88, 0x00, 0x57]
	st, c, n := decode(b)
	assert st == .ok && c.kind == .tap && c.code == 0x57 && c.ms == 5000 && n == 6
	st2, _, _ := decode(b[..5])
	assert st2 == .need_more
	st3, _, _ := decode([u8(0x40), 0x06, 0x13, 0x88, 0x01, 0x57])
	assert st3 == .invalid
	_, c4, _ := decode(enc_tap(0x57, 100000))
	assert c4.ms == 65535
}

fn test_invalid() {
	st, _, _ := decode([u8(0x02), 0x41])
	assert st == .invalid
	st2, _, _ := decode([u8(0xC0), 0x41])
	assert st2 == .invalid
	st3, _, _ := decode([u8(0x40), 0x7F])
	assert st3 == .invalid
}

fn test_ext() {
	st, c, n := decode(enc_mouse_move(-5, 300))
	assert st == .ok && c.kind == .mouse_move && c.x == -5 && c.y == 300 && n == 6
	st2, _, _ := decode(enc_mouse_move(1, 1)[..5])
	assert st2 == .need_more
	_, w, _ := decode(enc_wheel(-120))
	assert w.kind == .wheel && w.x == -120
	_, h, _ := decode(enc_hwheel(240))
	assert h.kind == .hwheel && h.x == 240
	_, s, _ := decode(enc_sleep(65535))
	assert s.kind == .sleep && s.ms == 65535
	_, r, _ := decode(enc_release_all())
	assert r.kind == .release_all
	_, p, _ := decode(enc_ping())
	assert p.kind == .ping
	st3, _, _ := decode([u8(0x01)])
	assert st3 == .need_more
}

fn test_hello() {
	tok := parse_uuid('{0F1E2D3C-4B5A-6978-8796-A5B4C3D2E1F0}')!
	assert uuid_str(tok) == '0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0'
	mut b := enc_hello('bot-1', tok)!
	b << [u8(0x01), 0x41]
	st, name, t, used := decode_hello(b)
	assert st == .ok && name == 'bot-1' && tokens_equal(t, tok) && used == 1 + 5 + 16
	st2, _, _, _ := decode_hello(b[..10])
	assert st2 == .need_more
	st3, _, _, _ := decode_hello([u8(32)])
	assert st3 == .invalid
	st4, _, _, _ := decode_hello([u8(0)])
	assert st4 == .invalid
	if _ := enc_hello('x'.repeat(32), tok) {
		assert false
	}
}

fn test_keys() {
	assert key_code('a')! == 0x41
	assert key_code('F12')! == 0x7B
	assert key_code('0x1b')! == 0x1B
	assert key_code('65')! == 65
	assert key_code('num5')! == 0x65
	assert key_code('lbutton')! == 0x01
	assert key_name(0x7B) == 'F12'
	assert key_name(0x20) == 'SPACE'
	assert is_mouse_button(0x05)
	assert !is_mouse_button(0x41)
	if _ := key_code('BLAH') {
		assert false
	}
}
