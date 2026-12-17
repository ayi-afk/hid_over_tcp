module main

// Minimal Win32 declarations needed by the program.
#include <windows.h>
#flag -luser32 -lgdi32 -lkernel32

pub struct WinRect {
mut:
	left   int
	top    int
	right  int
	bottom int
}

// MSG (48 bytes on x64) - passed by pointer only
struct WinMsg {
mut:
	hwnd    voidptr
	message u32
	pad0    u32
	wparam  usize
	lparam  isize
	time    u32
	pt_x    int
	pt_y    int
	pad1    u32
}

struct WndClassEx {
mut:
	cb_size     u32
	style       u32
	wnd_proc    voidptr
	cls_extra   int
	wnd_extra   int
	instance    voidptr
	icon        voidptr
	cursor      voidptr
	background  voidptr
	menu_name   voidptr
	class_name  voidptr
	icon_small  voidptr
}

struct ActCtx {
mut:
	cb_size       u32
	flags         u32
	source        voidptr
	proc_arch     u16
	lang_id       u16
	assembly_dir  voidptr
	resource_name voidptr
	app_name      voidptr
	module        voidptr
}

struct LvColumn {
mut:
	mask       u32
	fmt        int
	cx         int
	text       voidptr
	text_max   int
	sub_item   int
	image      int
	order      int
	cx_min     int
	cx_default int
	cx_ideal   int
}

struct LvItem {
mut:
	mask       u32
	item       int
	sub_item   int
	state      u32
	state_mask u32
	text       voidptr
	text_max   int
	image      int
	lparam     isize
	indent     int
	group_id   int
	columns    u32
	pu_columns voidptr
	pi_col_fmt voidptr
	group      int
}

struct InitCtrlsEx {
	size u32
	icc  u32
}

fn C.RegisterClassExW(voidptr) u16
fn C.CreateWindowExW(u32, voidptr, voidptr, u32, int, int, int, int, voidptr, voidptr, voidptr, voidptr) voidptr
fn C.DefWindowProcW(voidptr, u32, usize, isize) isize
fn C.GetMessageW(voidptr, voidptr, u32, u32) int
fn C.TranslateMessage(voidptr) int
fn C.DispatchMessageW(voidptr) isize
fn C.IsDialogMessageW(voidptr, voidptr) int
fn C.PostQuitMessage(int)
fn C.ShowWindow(voidptr, int) int
fn C.UpdateWindow(voidptr) int
fn C.DestroyWindow(voidptr) int
fn C.SendMessageW(voidptr, u32, usize, isize) isize
fn C.SetWindowTextW(voidptr, voidptr) int
fn C.GetWindowTextW(voidptr, voidptr, int) int
fn C.GetWindowTextLengthW(voidptr) int
fn C.EnableWindow(voidptr, int) int
fn C.SetTimer(voidptr, usize, u32, voidptr) usize
fn C.MessageBoxW(voidptr, voidptr, voidptr, u32) int
fn C.LoadCursorW(voidptr, voidptr) voidptr
fn C.LoadIconW(voidptr, voidptr) voidptr
fn C.CreateFontW(int, int, int, int, int, u32, u32, u32, u32, u32, u32, u32, u32, voidptr) voidptr
fn C.GetDC(voidptr) voidptr
fn C.ReleaseDC(voidptr, voidptr) int
fn C.GetDeviceCaps(voidptr, int) int
fn C.AdjustWindowRectEx(voidptr, u32, int, u32) int
fn C.SetWindowLongPtrW(voidptr, int, isize) isize
fn C.GetWindowLongPtrW(voidptr, int) isize
fn C.GetModuleHandleW(voidptr) voidptr
fn C.CreateMutexW(voidptr, int, voidptr) voidptr
fn C.MapVirtualKeyW(u32, u32) u32
fn C.GetAsyncKeyState(int) i16
fn C.LoadLibraryW(voidptr) voidptr
fn C.GetProcAddress(voidptr, &char) voidptr
fn C.GetSystemDirectoryW(voidptr, u32) u32
fn C.OpenClipboard(voidptr) int
fn C.EmptyClipboard() int
fn C.CloseClipboard() int
fn C.SetClipboardData(u32, voidptr) voidptr
fn C.GlobalAlloc(u32, usize) voidptr
fn C.GlobalLock(voidptr) voidptr
fn C.GlobalUnlock(voidptr) int
fn C.SetForegroundWindow(voidptr) int

// Functions missing from the tcc import libraries - loaded dynamically.
type FnNoArgs = fn () int

type FnTimePeriod = fn (u32) u32

// timer_1ms: system timer of 1 ms instead of ~15.6 ms (accurate tap timings)
fn timer_1ms() {
	p := win_proc('winmm.dll', 'timeBeginPeriod')
	if p != unsafe { nil } {
		f := unsafe { FnTimePeriod(p) }
		f(1)
	}
}

type FnCreateActCtx = fn (voidptr) voidptr

type FnActivateActCtx = fn (voidptr, voidptr) int

fn win_proc(dll string, name string) voidptr {
	lib := C.LoadLibraryW(wide(dll))
	if lib == unsafe { nil } {
		return unsafe { nil }
	}
	return C.GetProcAddress(lib, &char(name.str))
}

fn set_dpi_aware() {
	p := win_proc('user32.dll', 'SetProcessDPIAware')
	if p != unsafe { nil } {
		f := unsafe { FnNoArgs(p) }
		f()
	}
}

fn wide(s string) voidptr {
	return voidptr(s.to_wide())
}

fn win_get_text(h voidptr) string {
	n := C.GetWindowTextLengthW(h)
	if n <= 0 {
		return ''
	}
	mut buf := []u16{len: n + 1}
	C.GetWindowTextW(h, buf.data, n + 1)
	return unsafe { string_from_wide(&u16(buf.data)) }
}

fn win_set_text(h voidptr, s string) {
	C.SetWindowTextW(h, wide(s))
}

fn msg_box(owner voidptr, text string, title string) {
	C.MessageBoxW(owner, wide(text), wide(title), 0x30) // MB_ICONWARNING
}

// Enables the Windows control look (Common Controls v6) without a separate manifest file:
// borrows the manifest from the shell32.dll resources (resource 124).
fn enable_visual_styles() {
	mut dir := []u16{len: 260}
	C.GetSystemDirectoryW(dir.data, 260)
	dir_s := unsafe { string_from_wide(&u16(dir.data)) }
	mut ctx := ActCtx{
		cb_size:       u32(sizeof(ActCtx))
		flags:         0x4 | 0x8 // ASSEMBLY_DIRECTORY_VALID | RESOURCE_NAME_VALID
		source:        wide(dir_s + '\\shell32.dll')
		assembly_dir:  wide(dir_s)
		resource_name: voidptr(usize(124))
	}
	p_create := win_proc('kernel32.dll', 'CreateActCtxW')
	p_activate := win_proc('kernel32.dll', 'ActivateActCtx')
	if p_create != unsafe { nil } && p_activate != unsafe { nil } {
		create := unsafe { FnCreateActCtx(p_create) }
		activate := unsafe { FnActivateActCtx(p_activate) }
		h := create(&ctx)
		if isize(h) != -1 && h != unsafe { nil } {
			mut cookie := usize(0)
			activate(h, &cookie)
		}
	}
	lib := C.LoadLibraryW(wide('comctl32.dll'))
	if lib != unsafe { nil } {
		p := C.GetProcAddress(lib, c'InitCommonControlsEx')
		if p != unsafe { nil } {
			f := unsafe { FnInitCtrls(p) }
			icc := InitCtrlsEx{
				size: u32(sizeof(InitCtrlsEx))
				icc:  0x1 | 0x4000 // LISTVIEW | STANDARD
			}
			f(&icc)
		}
	}
}

type FnInitCtrls = fn (voidptr) int

fn set_clipboard_text(owner voidptr, s string) bool {
	w := s.to_wide()
	n := (s.len_utf8() + 1) * 2 + 8
	if C.OpenClipboard(owner) == 0 {
		return false
	}
	C.EmptyClipboard()
	hmem := C.GlobalAlloc(0x0002, usize(n)) // GMEM_MOVEABLE
	if hmem == unsafe { nil } {
		C.CloseClipboard()
		return false
	}
	dst := C.GlobalLock(hmem)
	unsafe { vmemcpy(dst, w, n - 8) }
	C.GlobalUnlock(hmem)
	C.SetClipboardData(13, hmem) // CF_UNICODETEXT
	C.CloseClipboard()
	return true
}
