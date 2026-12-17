module main

import rand
import time
import vinput

// control IDs (1 and 2 are not used - they are IDOK/IDCANCEL from IsDialogMessage)
const id_status = 100
const id_driver = 101
const id_port = 102
const id_local = 103
const id_token = 104
const id_newuuid = 105
const id_copy = 106
const id_maxhold = 107
const id_save = 108
const id_reset = 109
const id_clients_lbl = 110
const id_clients = 111
const id_kick = 112
const id_kickall = 113
const id_t_code = 114
const id_t_ms = 115
const id_t_delay = 116
const id_t_tap = 117
const id_t_press = 118
const id_t_release = 119
const id_t_xy = 120
const id_t_move = 121
const id_t_wheel_v = 122
const id_t_wheel = 123
const id_log = 124
const id_drv_install = 125
const id_drv_uninstall = 126
const id_kbd_dev = 127
const id_mouse_dev = 128

const wm_destroy = u32(0x0002)
const wm_close = u32(0x0010)
const wm_setfont = u32(0x0030)
const wm_command = u32(0x0111)
const wm_timer = u32(0x0113)
const wm_ctlcolorstatic = u32(0x0138)

const ws_child = u32(0x40000000)
const ws_visible = u32(0x10000000)
const ws_tabstop = u32(0x00010000)
const ws_vscroll = u32(0x00200000)
const ws_ex_clientedge = u32(0x00000200)

fn C.SetTextColor(voidptr, u32) u32
fn C.SetBkMode(voidptr, int) int
fn C.GetSysColorBrush(int) voidptr
fn C.GetDlgCtrlID(voidptr) int

struct Gui {
mut:
	hwnd         voidptr
	font         voidptr
	font_bold    voidptr
	dpi          int = 96
	yoff         int // vertical offset for controls created afterwards
	h            []voidptr = []voidptr{len: 256, init: unsafe { nil }}
	kbd_nums     []int // list position (from 1) -> keyboard number; position 0 = auto
	mouse_nums   []int
	shown_log    int
	shown_ver    int = -1
	row_ids      []int
	listening    bool
	driver_ok    bool
}

fn (g &Gui) sc(v int) int {
	return v * g.dpi / 96
}

fn (mut app App) ctl(id int, class string, text string, style u32, ex u32, x int, y int, w int, h int) voidptr {
	g := app.gui
	hwnd := C.CreateWindowExW(ex, wide(class), wide(text), ws_child | ws_visible | style,
		g.sc(x), g.sc(y + g.yoff), g.sc(w), g.sc(h), g.hwnd, voidptr(usize(id)), C.GetModuleHandleW(unsafe { nil }),
		unsafe { nil })
	C.SendMessageW(hwnd, wm_setfont, usize(g.font), 1)
	app.gui.h[id] = hwnd
	return hwnd
}

fn (mut app App) label(id int, text string, x int, y int, w int, h int) voidptr {
	return app.ctl(id, 'STATIC', text, 0x0200, 0, x, y, w, h) // SS_CENTERIMAGE
}

fn (mut app App) button(id int, text string, x int, y int, w int, h int) voidptr {
	return app.ctl(id, 'BUTTON', text, ws_tabstop, 0, x, y, w, h)
}

fn (mut app App) edit(id int, text string, x int, y int, w int, h int, extra u32) voidptr {
	return app.ctl(id, 'EDIT', text, ws_tabstop | 0x0080 | extra, ws_ex_clientedge, x, y,
		w, h) // ES_AUTOHSCROLL
}

fn (app &App) text_of(id int) string {
	return win_get_text(app.gui.h[id]).trim_space()
}

fn (mut app App) build_controls() {
	cfg := app.cfg
	app.label(id_status, 'Starting...', 12, 8, 640, 22)
	C.SendMessageW(app.gui.h[id_status], wm_setfont, usize(app.gui.font_bold), 1)
	app.ctl(id_driver, 'STATIC', app.engine.description(), 0x0200 | 0x4000, 0, 12, 30, 432,
		22) // SS_CENTERIMAGE | SS_ENDELLIPSIS
	app.button(id_drv_install, 'Install driver', 450, 29, 120, 24)
	app.button(id_drv_uninstall, 'Uninstall', 576, 29, 86, 24)

	// choice of the device through which events are sent
	app.label(0, 'Keyboard:', 12, 58, 68, 22)
	app.ctl(id_kbd_dev, 'COMBOBOX', '', ws_tabstop | ws_vscroll | 0x0003, 0, 80, 58, 260,
		300) // CBS_DROPDOWNLIST
	app.label(0, 'Mouse:', 350, 58, 40, 22)
	app.ctl(id_mouse_dev, 'COMBOBOX', '', ws_tabstop | ws_vscroll | 0x0003, 0, 390, 58, 272,
		300)
	app.fill_device_combos()
	app.gui.yoff = 30 // everything below is shifted down by one row

	app.label(0, 'Port:', 12, 60, 36, 22)
	app.edit(id_port, '${cfg.port}', 50, 60, 70, 22, 0x2000) // ES_NUMBER
	app.ctl(id_local, 'BUTTON', 'Localhost only (127.0.0.1)', ws_tabstop | 0x0003, 0, 140,
		60, 230, 22) // BS_AUTOCHECKBOX
	C.SendMessageW(app.gui.h[id_local], 0x00F1, usize(if cfg.localhost_only { 1 } else { 0 }),
		0) // BM_SETCHECK
	app.label(0, '(unchecked = listen on all interfaces, 0.0.0.0)', 372, 60, 290,
		22)

	app.label(0, 'Token (UUID):', 12, 90, 88, 22)
	app.edit(id_token, cfg.token, 100, 90, 300, 22, 0)
	app.button(id_newuuid, 'New UUID', 408, 89, 90, 24)
	app.button(id_copy, 'Copy', 504, 89, 70, 24)

	app.label(0, 'Max hold [s]:', 12, 122, 128, 22)
	app.edit(id_maxhold, '${cfg.max_hold_sec}', 140, 122, 60, 22, 0x2000)
	app.button(id_save, 'Save settings', 210, 121, 150, 24)
	app.button(id_reset, 'RESET - release all keys', 400, 116, 262, 32)
	C.SendMessageW(app.gui.h[id_reset], wm_setfont, usize(app.gui.font_bold), 1)

	app.label(id_clients_lbl, 'Connected clients: 0', 12, 158, 400, 20)
	C.SendMessageW(app.gui.h[id_clients_lbl], wm_setfont, usize(app.gui.font_bold), 1)
	lv := app.ctl(id_clients, 'SysListView32', '', ws_tabstop | 0x0001 | 0x0004 | 0x0008,
		ws_ex_clientedge, 12, 180, 650, 150) // LVS_REPORT | SINGLESEL | SHOWSELALWAYS
	C.SendMessageW(lv, 0x1036, 0x20 | 0x01, 0x20 | 0x01) // FULLROWSELECT | GRIDLINES
	cols := [['ID', '40'], ['Name', '150'], ['IP address:port', '170'], ['Connected', '90'],
		['Commands', '90'], ['Held', '80']]
	for i, c in cols {
		mut col := LvColumn{
			mask:     0x1 | 0x2 | 0x4 | 0x8
			cx:       app.gui.sc(c[1].int())
			text:     wide(c[0])
			sub_item: i
		}
		C.SendMessageW(lv, 0x1061, usize(i), isize(voidptr(&col))) // LVM_INSERTCOLUMNW
	}
	app.button(id_kick, 'Kick selected', 12, 336, 170, 26)
	app.button(id_kickall, 'Kick all', 188, 336, 150, 26)

	app.label(0, 'Test - send to self (TCP connection to 127.0.0.1 as client "self-test"):',
		12, 372, 650, 20)
	app.label(0, 'Key:', 12, 396, 54, 22)
	app.edit(id_t_code, 'A', 66, 396, 80, 22, 0)
	app.label(0, 'Time [ms]:', 154, 396, 62, 22)
	app.edit(id_t_ms, '50', 216, 396, 50, 22, 0x2000)
	app.label(0, 'Delay [s]:', 274, 396, 66, 22)
	app.edit(id_t_delay, '3', 340, 396, 36, 22, 0x2000)
	app.button(id_t_tap, 'Tap', 386, 395, 80, 24)
	app.button(id_t_press, 'Press', 472, 395, 92, 24)
	app.button(id_t_release, 'Release', 570, 395, 92, 24)

	app.label(0, 'Mouse dx,dy:', 12, 426, 70, 22)
	app.edit(id_t_xy, '100,0', 84, 426, 80, 22, 0)
	app.button(id_t_move, 'Move', 170, 425, 80, 24)
	app.label(0, 'Wheel:', 274, 426, 44, 22)
	app.edit(id_t_wheel_v, '120', 318, 426, 58, 22, 0)
	app.button(id_t_wheel, 'Scroll', 386, 425, 80, 24)
	app.label(0, 'Key: A, F5, SPACE, LBUTTON, 0x41 ...', 472, 426, 190, 22)

	app.label(0, 'Log:', 12, 458, 100, 18)
	app.ctl(id_log, 'LISTBOX', '', ws_vscroll | 0x0100 | 0x4000, ws_ex_clientedge, 12, 478,
		650, 180) // LBS_NOINTEGRALHEIGHT | LBS_NOSEL
}

// ---------------------------------------------------------------------------
// main window
// ---------------------------------------------------------------------------

fn wnd_proc(hwnd voidptr, msg u32, wp usize, lp isize) isize {
	ptr := C.GetWindowLongPtrW(hwnd, -21) // GWLP_USERDATA
	if ptr != 0 {
		mut app := unsafe { &App(voidptr(ptr)) }
		match msg {
			wm_command {
				app.on_command(int(wp & 0xffff), int((wp >> 16) & 0xffff))
				return 0
			}
			wm_timer {
				app.on_timer()
				return 0
			}
			wm_ctlcolorstatic {
				cid := C.GetDlgCtrlID(voidptr(lp))
				if cid == id_status || cid == id_driver {
					ok := if cid == id_status { app.gui.listening } else { app.gui.driver_ok }
					C.SetTextColor(voidptr(wp), if ok { u32(0x00207020) } else { u32(0x000000C0) })
					C.SetBkMode(voidptr(wp), 1) // TRANSPARENT
					return isize(C.GetSysColorBrush(15))
				}
			}
			wm_close {
				C.DestroyWindow(hwnd)
				return 0
			}
			wm_destroy {
				C.PostQuitMessage(0)
				return 0
			}
			else {}
		}
	}
	return C.DefWindowProcW(hwnd, msg, wp, lp)
}

fn (mut app App) run_gui() {
	set_dpi_aware()
	enable_visual_styles()
	hdc := C.GetDC(unsafe { nil })
	app.gui.dpi = C.GetDeviceCaps(hdc, 90) // LOGPIXELSY
	C.ReleaseDC(unsafe { nil }, hdc)
	if app.gui.dpi < 96 {
		app.gui.dpi = 96
	}
	app.gui.font = C.CreateFontW(-app.gui.sc(12), 0, 0, 0, 400, 0, 0, 0, 1, 0, 0, 5, 0,
		wide('Segoe UI'))
	app.gui.font_bold = C.CreateFontW(-app.gui.sc(12), 0, 0, 0, 700, 0, 0, 0, 1, 0, 0, 5,
		0, wide('Segoe UI'))
	hinst := C.GetModuleHandleW(unsafe { nil })
	cls := wide('VInputServerWnd')
	mut wc := WndClassEx{
		cb_size:    u32(sizeof(WndClassEx))
		wnd_proc:   voidptr(wnd_proc)
		instance:   hinst
		cursor:     C.LoadCursorW(unsafe { nil }, voidptr(usize(32512))) // IDC_ARROW
		icon:       C.LoadIconW(unsafe { nil }, voidptr(usize(32512))) // IDI_APPLICATION
		background: voidptr(usize(16)) // COLOR_BTNFACE + 1
		class_name: cls
	}
	C.RegisterClassExW(&wc)
	style := u32(0x00C00000 | 0x00080000 | 0x00020000 | 0x02000000) // CAPTION|SYSMENU|MINIMIZEBOX|CLIPCHILDREN
	mut r := WinRect{0, 0, app.gui.sc(674), app.gui.sc(700)}
	C.AdjustWindowRectEx(&r, style, 0, 0x00010000) // WS_EX_CONTROLPARENT
	app.gui.hwnd = C.CreateWindowExW(0x00010000, cls, wide('Wirtualna klawiatura i mysz (HID przez TCP)'),
		style, int(u32(0x80000000)), int(u32(0x80000000)), r.right - r.left, r.bottom - r.top, unsafe { nil },
		unsafe { nil }, hinst, unsafe { nil }) // CW_USEDEFAULT
	if app.gui.hwnd == unsafe { nil } {
		return
	}
	C.SetWindowLongPtrW(app.gui.hwnd, -21, isize(voidptr(app)))
	app.build_controls()
	app.on_timer()
	C.ShowWindow(app.gui.hwnd, 5)
	C.UpdateWindow(app.gui.hwnd)
	C.SetTimer(app.gui.hwnd, 1, 250, unsafe { nil })
	mut msg := WinMsg{}
	for C.GetMessageW(&msg, unsafe { nil }, 0, 0) > 0 {
		if C.IsDialogMessageW(app.gui.hwnd, &msg) == 0 {
			C.TranslateMessage(&msg)
			C.DispatchMessageW(&msg)
		}
	}
}

// ---------------------------------------------------------------------------
// refresh (250 ms timer)
// ---------------------------------------------------------------------------

struct ClientRow {
	id    int
	name  string
	addr  string
	since time.Time
	cmds  u64
}

fn fmt_dur(sec i64) string {
	h := sec / 3600
	m := (sec % 3600) / 60
	s := sec % 60
	if h > 0 {
		return '${h}:${m:02}:${s:02}'
	}
	return '${m}:${s:02}'
}

fn (mut app App) on_timer() {
	app.mu.lock()
	status := app.listen_status
	listening := app.listening
	new_logs := if app.log_total > app.gui.shown_log {
		k := app.log_total - app.gui.shown_log
		start := if app.logs.len > k { app.logs.len - k } else { 0 }
		app.logs[start..].clone()
	} else {
		[]string{}
	}
	app.gui.shown_log = app.log_total
	ver := app.clients_ver
	mut rows := []ClientRow{}
	for _, c in app.clients {
		rows << ClientRow{c.id, c.name, c.addr, c.since, c.cmds}
	}
	app.mu.unlock()
	rows.sort(a.id < b.id)
	held := app.engine.held_counts()

	// status
	app.gui.listening = listening
	app.gui.driver_ok = app.engine.ok
	app.mu.lock()
	drv_note := app.driver_note
	drv_busy := app.driver_busy
	app.mu.unlock()
	drv_text := if drv_note != '' {
		'Driver: ${drv_note}  |  ${app.engine.description()}'
	} else {
		app.engine.description()
	}
	if win_get_text(app.gui.h[id_driver]) != drv_text {
		win_set_text(app.gui.h[id_driver], drv_text)
	}
	C.EnableWindow(app.gui.h[id_drv_install], int(!drv_busy))
	C.EnableWindow(app.gui.h[id_drv_uninstall], int(!drv_busy))
	st := if listening { '${status}   |   clients: ${rows.len}' } else { status }
	if win_get_text(app.gui.h[id_status]) != st {
		win_set_text(app.gui.h[id_status], st)
	}
	win_set_text(app.gui.h[id_clients_lbl], 'Connected clients: ${rows.len}')

	// log
	lb := app.gui.h[id_log]
	for line in new_logs {
		C.SendMessageW(lb, 0x0180, 0, isize(wide(line))) // LB_ADDSTRING
	}
	if new_logs.len > 0 {
		mut cnt := int(C.SendMessageW(lb, 0x018B, 0, 0)) // LB_GETCOUNT
		for cnt > 500 {
			C.SendMessageW(lb, 0x0182, 0, 0) // LB_DELETESTRING
			cnt--
		}
		C.SendMessageW(lb, 0x0197, usize(cnt - 1), 0) // LB_SETTOPINDEX
	}

	// clients table
	lv := app.gui.h[id_clients]
	now := time.now()
	if ver != app.gui.shown_ver {
		sel := app.selected_client()
		C.SendMessageW(lv, 0x1009, 0, 0) // LVM_DELETEALLITEMS
		app.gui.row_ids = []int{}
		for i, r in rows {
			mut it := LvItem{
				mask: 0x1
				item: i
				text: wide('${r.id}')
			}
			C.SendMessageW(lv, 0x104D, 0, isize(voidptr(&it))) // LVM_INSERTITEMW
			app.lv_set(i, 1, r.name)
			app.lv_set(i, 2, r.addr)
			app.gui.row_ids << r.id
			if r.id == sel {
				mut st_it := LvItem{
					state:      2
					state_mask: 2
				}
				C.SendMessageW(lv, 0x102B, usize(i), isize(voidptr(&st_it))) // LVM_SETITEMSTATE
			}
		}
		app.gui.shown_ver = ver
	}
	for i, r in rows {
		app.lv_set(i, 3, fmt_dur((now - r.since) / time.second))
		app.lv_set(i, 4, '${r.cmds}')
		app.lv_set(i, 5, '${held[r.id]}')
	}
}

fn (mut app App) lv_set(row int, col int, text string) {
	mut it := LvItem{
		sub_item: col
		text:     wide(text)
	}
	C.SendMessageW(app.gui.h[id_clients], 0x1074, usize(row), isize(voidptr(&it))) // LVM_SETITEMTEXTW
}

fn (app &App) selected_client() int {
	idx := int(C.SendMessageW(app.gui.h[id_clients], 0x100C, usize(isize(-1)), 2)) // LVM_GETNEXTITEM, LVNI_SELECTED
	if idx >= 0 && idx < app.gui.row_ids.len {
		return app.gui.row_ids[idx]
	}
	return 0
}

// ---------------------------------------------------------------------------
// actions
// ---------------------------------------------------------------------------

fn (mut app App) on_command(id int, code int) {
	if id in [id_kbd_dev, id_mouse_dev] {
		if code == 1 { // CBN_SELCHANGE
			app.device_changed()
		}
		return
	}
	if code != 0 { // BN_CLICKED only
		return
	}
	match id {
		id_local { app.toggle_local() }
		id_newuuid { app.new_uuid() }
		id_copy { app.copy_token() }
		id_save { app.save_settings() }
		id_reset { app.do_reset() }
		id_kick { app.kick(app.selected_client()) }
		id_kickall { app.kick(-1) }
		id_drv_install { app.driver_button(true) }
		id_drv_uninstall { app.driver_button(false) }
		id_t_tap, id_t_press, id_t_release { app.test_key(id) }
		id_t_move, id_t_wheel { app.test_mouse(id) }
		else {}
	}
}

fn (mut app App) persist() {
	app.mu.lock()
	cfg := app.cfg
	app.mu.unlock()
	save_config(app.cfg_path, cfg) or { app.log('Cannot save configuration: ${err.msg()}') }
}

fn (mut app App) toggle_local() {
	checked := C.SendMessageW(app.gui.h[id_local], 0x00F0, 0, 0) == 1 // BM_GETCHECK
	app.mu.lock()
	app.cfg.localhost_only = checked
	app.net_gen++
	app.mu.unlock()
	app.persist()
	app.log(if checked {
		'Mode: localhost only - listener restarted, clients disconnected'
	} else {
		'Mode: any host (0.0.0.0) - listener restarted, clients disconnected'
	})
}

fn (mut app App) new_uuid() {
	ans := C.MessageBoxW(app.gui.hwnd, wide('Generate a new UUID token?\nAll clients will be disconnected and will need the new token.'),
		wide('New token'), 0x4 | 0x20) // MB_YESNO | MB_ICONQUESTION
	if ans != 6 { // IDYES
		return
	}
	t := rand.uuid_v4()
	win_set_text(app.gui.h[id_token], t)
	app.mu.lock()
	app.cfg.token = t
	app.net_gen++
	app.mu.unlock()
	app.persist()
	app.log('New token generated, clients disconnected')
}

fn (mut app App) copy_token() {
	if set_clipboard_text(app.gui.hwnd, app.text_of(id_token)) {
		app.log('Token copied to clipboard')
	}
}

fn (mut app App) save_settings() {
	port := app.text_of(id_port).int()
	if port < 1 || port > 65535 {
		msg_box(app.gui.hwnd, 'Port must be a number from 1 to 65535', 'Error')
		return
	}
	tok_s := app.text_of(id_token).to_lower()
	tok := vinput.parse_uuid(tok_s) or {
		msg_box(app.gui.hwnd, 'Token must be a UUID, e.g. 123e4567-e89b-12d3-a456-426614174000',
			'Error')
		return
	}
	norm := vinput.uuid_str(tok)
	max_hold := app.text_of(id_maxhold).int()
	if max_hold < 1 || max_hold > 86400 {
		msg_box(app.gui.hwnd, 'Max hold time: 1..86400 s', 'Error')
		return
	}
	win_set_text(app.gui.h[id_token], norm)
	app.mu.lock()
	restart := port != app.cfg.port || norm != app.cfg.token
	app.cfg.port = port
	app.cfg.token = norm
	app.cfg.max_hold_sec = max_hold
	if restart {
		app.net_gen++
	}
	app.mu.unlock()
	app.persist()
	app.log('Settings saved (port ${port}, max hold ${max_hold} s)' +
		if restart { ' - listener restarted, clients disconnected' } else { '' })
}

// fill_device_combos - "Auto" + detected devices; selects the setting from the configuration
fn (mut app App) fill_device_combos() {
	kn, kid, mn, mid := app.engine.device_lists()
	cur_k, cur_m := app.engine.current_devices()
	app.gui.kbd_nums = kn
	app.gui.mouse_nums = mn
	pairs := [[id_kbd_dev, app.cfg.keyboard_device, cur_k], [id_mouse_dev, app.cfg.mouse_device, cur_m]]
	for p in pairs {
		cb := app.gui.h[p[0]]
		nums := if p[0] == id_kbd_dev { kn } else { mn }
		ids := if p[0] == id_kbd_dev { kid } else { mid }
		auto_txt := if app.engine.ok {
			'Auto (now: ${p[2]})'
		} else {
			'Auto (driver inactive)'
		}
		C.SendMessageW(cb, 0x0143, 0, isize(wide(auto_txt))) // CB_ADDSTRING
		mut sel := 0
		for i, n in nums {
			C.SendMessageW(cb, 0x0143, 0, isize(wide('${n}: ${ids[i]}')))
			if n == p[1] {
				sel = i + 1
			}
		}
		C.SendMessageW(cb, 0x014E, usize(sel), 0) // CB_SETCURSEL
		C.SendMessageW(cb, 0x0160, usize(app.gui.sc(460)), 0) // CB_SETDROPPEDWIDTH
		C.EnableWindow(cb, int(app.engine.ok))
	}
}

fn (mut app App) combo_pref(id int, nums []int) int {
	idx := int(C.SendMessageW(app.gui.h[id], 0x0147, 0, 0)) // CB_GETCURSEL
	return if idx >= 1 && idx <= nums.len { nums[idx - 1] } else { 0 }
}

fn (mut app App) device_changed() {
	kp := app.combo_pref(id_kbd_dev, app.gui.kbd_nums)
	mp := app.combo_pref(id_mouse_dev, app.gui.mouse_nums)
	app.mu.lock()
	app.cfg.keyboard_device = kp
	app.cfg.mouse_device = mp
	app.mu.unlock()
	app.persist()
	app.engine.set_devices(kp, mp)
	app.log('Devices: ${app.engine.description()}')
	app.log('    keyboard: ${app.engine.ic.kbd_id}')
	app.log('    mouse: ${app.engine.ic.mouse_id}')
}

fn (mut app App) driver_button(install bool) {
	q := if install {
		'Install the Interception driver?\n\nA UAC prompt (administrator) will appear. After installation you must RESTART the computer.\nThe driver covers all keyboards and mice, but the program sends events through only one device of each kind.'
	} else {
		'Uninstall the Interception driver?\n\nA UAC prompt (administrator) will appear. After uninstalling you must RESTART the computer.'
	}
	if C.MessageBoxW(app.gui.hwnd, wide(q), wide('Interception driver'), 0x4 | 0x20) != 6 {
		return
	}
	app.set_driver_busy(true)
	spawn app.driver_action(install)
}

fn (mut app App) do_reset() {
	n := app.engine.release_all()
	app.log('RESET: released ${n} keys/buttons')
}

fn (mut app App) kick(id int) {
	app.mu.lock()
	mut names := []string{}
	for cid, mut c in app.clients {
		if id == -1 || cid == id {
			c.kick = true
			names << '#${cid} "${c.name}"'
		}
	}
	app.mu.unlock()
	if names.len == 0 {
		if id != -1 {
			msg_box(app.gui.hwnd, 'Select a client in the table.', 'Kick')
		}
		return
	}
	app.log('Kicking: ${names.join(', ')}')
}

fn (mut app App) test_prefix() []u8 {
	delay := app.text_of(id_t_delay).int()
	if delay > 0 {
		return vinput.enc_sleep(delay * 1000)
	}
	return []u8{}
}

fn (mut app App) test_send(data []u8, what string) {
	app.self_send(data) or {
		app.log('Test: ${err.msg()}')
		return
	}
	delay := app.text_of(id_t_delay).int()
	app.log('Test: sent ${what}' + if delay > 0 { ' (in ${delay} s)' } else { '' })
}

fn (mut app App) test_key(id int) {
	code := vinput.key_code(app.text_of(id_t_code)) or {
		msg_box(app.gui.hwnd, err.msg(), 'Test')
		return
	}
	mut data := app.test_prefix()
	name := vinput.key_name(code)
	match id {
		id_t_tap {
			ms := app.text_of(id_t_ms).int()
			data << vinput.enc_tap(code, ms)
			app.test_send(data, 'tap ${name} ${ms} ms')
		}
		id_t_press {
			data << vinput.enc_press(code)
			app.test_send(data, 'press ${name}')
		}
		else {
			data << vinput.enc_release(code)
			app.test_send(data, 'release ${name}')
		}
	}
}

fn (mut app App) test_mouse(id int) {
	mut data := app.test_prefix()
	if id == id_t_move {
		parts := app.text_of(id_t_xy).split(',')
		if parts.len != 2 {
			msg_box(app.gui.hwnd, 'Enter dx,dy, e.g. 100,-20', 'Test')
			return
		}
		dx := parts[0].trim_space().int()
		dy := parts[1].trim_space().int()
		data << vinput.enc_mouse_move(dx, dy)
		app.test_send(data, 'mouse move ${dx},${dy}')
	} else {
		d := app.text_of(id_t_wheel_v).int()
		data << vinput.enc_wheel(d)
		app.test_send(data, 'wheel ${d}')
	}
}
