module main

import os
import dl
import sync
import time
import vinput

// ---------------------------------------------------------------------------
// Input EXCLUSIVELY through the Interception driver (third_party/interception).
//
// Interception is a signed pair of kernel filter drivers (keyboard.sys, mouse.sys)
// attached to the stack of every HID keyboard/mouse between the HID driver (kbdhid/mouhid)
// and the class driver (kbdclass/mouclass). interception_send() feeds a packet to the
// class driver as if it came from a physical HID device - the system
// (Raw Input, DirectInput, WM_KEYDOWN) sees it as hardware input, without the "injected" flag.
// There is no SendInput here.
// ---------------------------------------------------------------------------

type IcCreate = fn () voidptr

type IcSend = fn (voidptr, int, voidptr, u32) int

type IcHwid = fn (voidptr, int, voidptr, u32) u32

// InterceptionKeyStroke
struct IcKey {
mut:
	code  u16
	state u16
	info  u32
}

// InterceptionMouseStroke
struct IcMouse {
mut:
	state   u16
	flags   u16
	rolling i16
	pad     i16
	x       int
	y       int
	info    u32
}

struct Interception {
mut:
	ok       bool
	err      string
	ctx      voidptr
	send     IcSend = unsafe { nil }
	kbd      int
	mouse    int
	kbd_id   string
	mouse_id string
	devices  []string // all detected devices (for the log)
	note     string   // e.g. the selected device is absent
	kbd_ids   map[int]string // keyboard number 1..10 -> hardware ID
	mouse_ids map[int]string // mouse number 1..10 -> hardware ID
}

// select_devices: kbd_pref / mouse_pref 1..10, 0 = auto (first physical)
fn (mut ic Interception) select_devices(kbd_pref int, mouse_pref int) {
	ic.note = ''
	ic.kbd = pick_device(ic.kbd_ids, kbd_pref)
	ic.kbd_id = ic.kbd_ids[ic.kbd] or { '' }
	m := pick_device(ic.mouse_ids, mouse_pref)
	ic.mouse = if m > 0 { m + 10 } else { 0 }
	ic.mouse_id = ic.mouse_ids[m] or { '' }
	if kbd_pref > 0 && kbd_pref !in ic.kbd_ids {
		ic.note += 'keyboard ${kbd_pref} absent - using ${ic.kbd}. '
	}
	if mouse_pref > 0 && mouse_pref !in ic.mouse_ids {
		ic.note += 'mouse ${mouse_pref} absent - using ${m}. '
	}
}

fn hwid_str(b []u8, n u32) string {
	// the hardware ID is UTF-16, multi-string (multi-sz) - take the first one
	mut s := []u8{}
	mut i := 0
	for i + 1 < int(n) {
		c := u16(b[i]) | (u16(b[i + 1]) << 8)
		if c == 0 {
			break
		}
		s << if c < 128 { u8(c) } else { `?` }
		i += 2
	}
	return s.bytestr()
}

// load_interception: kbd_pref 1..10 / mouse_pref 1..10 selects the device, 0 = first detected
fn load_interception(kbd_pref int, mouse_pref int) Interception {
	mut ic := Interception{}
	// interception.dll is embedded in the exe and extracted at startup (driver.v)
	path := extract_driver_files() or {
		ic.err = 'cannot extract interception.dll: ${err.msg()}'
		return ic
	}
	lib := dl.open_opt(os.join_path(path, 'interception.dll'), dl.rtld_lazy) or {
		ic.err = 'cannot load ${path}'
		return ic
	}
	p_create := dl.sym_opt(lib, 'interception_create_context') or {
		ic.err = 'bad interception.dll'
		return ic
	}
	p_send := dl.sym_opt(lib, 'interception_send') or {
		ic.err = 'bad interception.dll'
		return ic
	}
	p_hwid := dl.sym_opt(lib, 'interception_get_hardware_id') or {
		ic.err = 'bad interception.dll'
		return ic
	}
	create := unsafe { IcCreate(p_create) }
	hwid := unsafe { IcHwid(p_hwid) }
	ic.send = unsafe { IcSend(p_send) }
	ic.ctx = create()
	if ic.ctx == unsafe { nil } {
		ic.err = if driver_files_installed() {
			'driver installed but not active - RESTART the computer'
		} else {
			'Interception driver is not installed - click "Install driver"'
		}
		return ic
	}
	mut buf := []u8{len: 1024}
	// keyboards: devices 1..10, mice: 11..20. Events always go through ONE device
	// of each kind, so nothing is duplicated; physical input passes through unchanged.
	mut kbd_ids := map[int]string{}
	mut mouse_ids := map[int]string{}
	for d in 1 .. 21 {
		n := hwid(ic.ctx, d, buf.data, u32(buf.len))
		if n > 0 && n <= u32(buf.len) {
			id := hwid_str(buf, n)
			if d <= 10 {
				kbd_ids[d] = id
				ic.devices << 'keyboard ${d}: ${id}'
			} else {
				mouse_ids[d - 10] = id
				ic.devices << 'mouse ${d - 10}: ${id}'
			}
		}
	}
	ic.kbd_ids = kbd_ids.clone()
	ic.mouse_ids = mouse_ids.clone()
	ic.select_devices(kbd_pref, mouse_pref)
	if ic.kbd == 0 && ic.mouse == 0 {
		ic.err = 'Interception sees no keyboard or mouse (restart after installing)'
		return ic
	}
	ic.ok = true
	return ic
}

fn pick_device(ids map[int]string, pref int) int {
	if pref > 0 && pref in ids {
		return pref
	}
	// auto: first PHYSICAL device (with VID_ in the ID); virtual ones
	// (e.g. HID\VMulti from tablet drivers) only when there are no others
	mut best := 0
	mut best_virtual := 0
	for d, id in ids {
		if id.to_upper().contains('VID_') {
			if best == 0 || d < best {
				best = d
			}
		} else if best_virtual == 0 || d < best_virtual {
			best_virtual = d
		}
	}
	return if best > 0 { best } else { best_virtual }
}

// ---------------------------------------------------------------------------
// Scan codes (set 1) for VK codes
// ---------------------------------------------------------------------------

struct ScanCode {
	code u16
	e0   bool
	e1   bool
	ok   bool
}

const extended_vks = [u8(0x21), 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2D, 0x2E, 0x5B, 0x5C,
	0x5D, 0x6F, 0xA3, 0xA5]

// E0 scan codes of media / browser keys
const media_scans = {
	u8(0xA6): u16(0x6A) // BROWSER_BACK
	0xA7:     0x69 // BROWSER_FORWARD
	0xA8:     0x67 // BROWSER_REFRESH
	0xA9:     0x68 // BROWSER_STOP
	0xAA:     0x65 // BROWSER_SEARCH
	0xAB:     0x66 // BROWSER_FAVORITES
	0xAC:     0x32 // BROWSER_HOME
	0xAD:     0x20 // VOLUME_MUTE
	0xAE:     0x2E // VOLUME_DOWN
	0xAF:     0x30 // VOLUME_UP
	0xB0:     0x19 // MEDIA_NEXT
	0xB1:     0x10 // MEDIA_PREV
	0xB2:     0x24 // MEDIA_STOP
	0xB3:     0x22 // MEDIA_PLAY_PAUSE
	0xB4:     0x6C // LAUNCH_MAIL
	0xB5:     0x6D // LAUNCH_MEDIA_SELECT
	0xB6:     0x6B // LAUNCH_APP1
	0xB7:     0x21 // LAUNCH_APP2
}

fn scan_for(vk u8) ScanCode {
	match vk {
		0x13 { return ScanCode{0x1D, false, true, true} } // Pause: E1 1D (+45 sent separately)
		0x2C { return ScanCode{0x37, true, false, true} } // PrintScreen
		0x90 { return ScanCode{0x45, false, false, true} } // NumLock
		0x10 { return ScanCode{0x2A, false, false, true} } // SHIFT -> left
		0x11 { return ScanCode{0x1D, false, false, true} } // CTRL -> left
		0x12 { return ScanCode{0x38, false, false, true} } // ALT -> left
		else {}
	}
	if sc := media_scans[vk] {
		return ScanCode{sc, true, false, true}
	}
	sc := C.MapVirtualKeyW(u32(vk), 0) & 0xff // MAPVK_VK_TO_VSC
	if sc == 0 {
		return ScanCode{}
	}
	return ScanCode{u16(sc), vk in extended_vks, false, true}
}

// ---------------------------------------------------------------------------
// Engine: tracking of pressed keys (owner, time) + sending
// ---------------------------------------------------------------------------

struct Held {
	owner      int
	since      i64
	release_at i64 // > 0: scheduled release (tap); 0: held until release
}

@[heap]
struct Engine {
mut:
	mu   &sync.Mutex = sync.new_mutex()
	held map[u8]Held
	ic   Interception
	desc string
	ok   bool
}

fn now_ms() i64 {
	return time.ticks()
}

fn new_engine(kbd_pref int, mouse_pref int) &Engine {
	mut e := &Engine{}
	e.ic = load_interception(kbd_pref, mouse_pref)
	e.ok = e.ic.ok
	e.update_desc()
	return e
}

// update_desc - call under e.mu (or before threads start)
fn (mut e Engine) update_desc() {
	if e.ic.ok {
		kb := if e.ic.kbd > 0 { 'keyboard ${e.ic.kbd}' } else { 'NO keyboard' }
		ms := if e.ic.mouse > 0 { 'mouse ${e.ic.mouse - 10}' } else { 'NO mouse' }
		e.desc = 'HID via Interception: ${kb}, ${ms}' + if e.ic.note != '' {
			' (${e.ic.note.trim_space()})'
		} else {
			''
		}
	} else {
		e.desc = 'INACTIVE - ${e.ic.err}'
	}
}

fn (e &Engine) description() string {
	e.mu.lock()
	defer {
		e.mu.unlock()
	}
	return e.desc
}

// set_devices - change keyboard/mouse at runtime (releases everything first)
fn (mut e Engine) set_devices(kbd_pref int, mouse_pref int) {
	if !e.ok {
		return
	}
	e.release_all()
	e.mu.lock()
	defer {
		e.mu.unlock()
	}
	e.ic.select_devices(kbd_pref, mouse_pref)
	e.update_desc()
}

// device_lists - (number, ID) of detected keyboards and mice, sorted
fn (e &Engine) device_lists() ([]int, []string, []int, []string) {
	e.mu.lock()
	defer {
		e.mu.unlock()
	}
	mut kn := e.ic.kbd_ids.keys()
	kn.sort()
	mut mn := e.ic.mouse_ids.keys()
	mn.sort()
	return kn, kn.map(e.ic.kbd_ids[it]), mn, mn.map(e.ic.mouse_ids[it])
}

fn (e &Engine) current_devices() (int, int) {
	e.mu.lock()
	defer {
		e.mu.unlock()
	}
	return e.ic.kbd, if e.ic.mouse > 0 { e.ic.mouse - 10 } else { 0 }
}

fn mouse_bits(vk u8, down bool) u16 {
	return match vk {
		0x01 { if down { u16(0x001) } else { u16(0x002) } }
		0x02 { if down { u16(0x004) } else { u16(0x008) } }
		0x04 { if down { u16(0x010) } else { u16(0x020) } }
		0x05 { if down { u16(0x040) } else { u16(0x080) } }
		else { if down { u16(0x100) } else { u16(0x200) } }
	}
}

// raw_button - call under e.mu
fn (mut e Engine) raw_button(vk u8, down bool) bool {
	if !e.ok {
		return false
	}
	if vinput.is_mouse_button(vk) {
		if e.ic.mouse == 0 {
			return false
		}
		mut s := IcMouse{
			state: mouse_bits(vk, down)
		}
		e.ic.send(e.ic.ctx, e.ic.mouse, &s, 1)
		return true
	}
	if e.ic.kbd == 0 {
		return false
	}
	sc := scan_for(vk)
	if !sc.ok {
		return false
	}
	up := u16(if down { 0 } else { 1 })
	if sc.e1 {
		// Pause: E1 1D, then 45 (hardware does not send a separate "release" - we send it on press)
		if down {
			mut a := IcKey{
				code:  0x1D
				state: 0x04
			}
			e.ic.send(e.ic.ctx, e.ic.kbd, &a, 1)
			mut b := IcKey{
				code: 0x45
			}
			e.ic.send(e.ic.ctx, e.ic.kbd, &b, 1)
			a.state = 0x04 | 1
			e.ic.send(e.ic.ctx, e.ic.kbd, &a, 1)
			b.state = 1
			e.ic.send(e.ic.ctx, e.ic.kbd, &b, 1)
		}
		return true
	}
	mut s := IcKey{
		code:  sc.code
		state: up | u16(if sc.e0 { 2 } else { 0 })
	}
	e.ic.send(e.ic.ctx, e.ic.kbd, &s, 1)
	return true
}

// --- engine API (thread-safe) ---

fn (mut e Engine) button(vk u8, down bool, owner int) bool {
	if vk == 0 {
		return true
	}
	e.mu.lock()
	defer {
		e.mu.unlock()
	}
	if !e.ok {
		return false
	}
	if down {
		// an explicit press cancels a scheduled release from an earlier tap
		e.held[vk] = Held{
			owner: owner
			since: now_ms()
		}
	} else {
		e.held.delete(vk)
	}
	return e.raw_button(vk, down)
}

// tap: presses immediately and schedules the release after ms; does NOT wait. A later tap of
// the same key moves the release deadline (last one wins).
fn (mut e Engine) tap(vk u8, ms int, owner int) bool {
	if vk == 0 {
		return true
	}
	e.mu.lock()
	defer {
		e.mu.unlock()
	}
	if !e.ok {
		return false
	}
	if ms <= 0 {
		e.held.delete(vk)
		ok := e.raw_button(vk, true)
		e.raw_button(vk, false)
		return ok
	}
	now := now_ms()
	e.held[vk] = Held{
		owner:      owner
		since:      now
		release_at: now + ms
	}
	return e.raw_button(vk, true)
}

// release_due: releases keys whose tap time has elapsed
fn (mut e Engine) release_due() {
	e.mu.lock()
	defer {
		e.mu.unlock()
	}
	now := now_ms()
	mut due := []u8{}
	for vk, h in e.held {
		if h.release_at > 0 && now >= h.release_at {
			due << vk
		}
	}
	for vk in due {
		e.held.delete(vk)
		e.raw_button(vk, false)
	}
}

fn (mut e Engine) mouse_move(dx int, dy int) bool {
	e.mu.lock()
	defer {
		e.mu.unlock()
	}
	if !e.ok || e.ic.mouse == 0 {
		return false
	}
	mut s := IcMouse{
		flags: 0 // INTERCEPTION_MOUSE_MOVE_RELATIVE
		x:     dx
		y:     dy
	}
	e.ic.send(e.ic.ctx, e.ic.mouse, &s, 1)
	return true
}

fn (mut e Engine) wheel(delta int, horizontal bool) bool {
	e.mu.lock()
	defer {
		e.mu.unlock()
	}
	if !e.ok || e.ic.mouse == 0 {
		return false
	}
	mut s := IcMouse{
		state:   u16(if horizontal { 0x800 } else { 0x400 })
		rolling: i16(delta)
	}
	e.ic.send(e.ic.ctx, e.ic.mouse, &s, 1)
	return true
}

// release_all: releases everything we track + everything Windows sees as pressed.
fn (mut e Engine) release_all() int {
	e.mu.lock()
	defer {
		e.mu.unlock()
	}
	mut n := 0
	for vk in e.held.keys() {
		e.raw_button(vk, false)
		n++
	}
	e.held.clear()
	for v in 1 .. 255 {
		vk := u8(v)
		if vk in [u8(0x10), 0x11, 0x12, 0x13] {
			continue // generic SHIFT/CTRL/ALT are released via L/R; Pause has no state
		}
		if u16(C.GetAsyncKeyState(v)) & 0x8000 != 0 {
			e.raw_button(vk, false)
			n++
		}
	}
	return n
}

fn (mut e Engine) release_owner(owner int) []u8 {
	e.mu.lock()
	defer {
		e.mu.unlock()
	}
	mut out := []u8{}
	for vk, h in e.held {
		if h.owner == owner {
			out << vk
		}
	}
	for vk in out {
		e.held.delete(vk)
		e.raw_button(vk, false)
	}
	return out
}

// expire: releases keys held longer than max_ms. Returns (owner, code in the since field).
fn (mut e Engine) expire(max_ms i64) []Held {
	e.mu.lock()
	defer {
		e.mu.unlock()
	}
	now := now_ms()
	mut gone := []u8{}
	mut out := []Held{}
	for vk, h in e.held {
		if now - h.since > max_ms {
			gone << vk
			out << Held{
				owner: h.owner
				since: i64(vk)
			}
		}
	}
	for vk in gone {
		e.held.delete(vk)
		e.raw_button(vk, false)
	}
	return out
}

fn (e &Engine) held_counts() map[int]int {
	e.mu.lock()
	defer {
		e.mu.unlock()
	}
	mut m := map[int]int{}
	for _, h in e.held {
		m[h.owner]++
	}
	return m
}
