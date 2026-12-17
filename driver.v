module main

import os

// The Interception driver is part of the application: the installer and library are embedded
// in the exe and extracted to %TEMP%\vinput_interception at startup.
const embedded_dll = $embed_file('third_party/interception/library/x64/interception.dll')
const embedded_installer = $embed_file('third_party/interception/install-interception.exe')

// SHELLEXECUTEINFOW (112 bytes on x64)
struct ShellExecInfo {
mut:
	cb_size    u32
	mask       u32
	hwnd       voidptr
	verb       voidptr
	file       voidptr
	params     voidptr
	dir        voidptr
	show       int
	inst_app   voidptr
	id_list    voidptr
	class      voidptr
	hkey_class voidptr
	hotkey     u32
	icon       voidptr
	process    voidptr
}

type FnShellExecuteEx = fn (voidptr) int

fn driver_dir() string {
	return os.join_path(os.temp_dir(), 'vinput_interception')
}

fn write_if_changed(path string, data []u8) ! {
	if os.exists(path) && os.file_size(path) == u64(data.len) {
		if os.read_bytes(path) or { []u8{} } == data {
			return
		}
	}
	os.write_bytes(path, data)!
}

// extract_driver_files extracts interception.dll and install-interception.exe; returns the directory
fn extract_driver_files() !string {
	dir := driver_dir()
	os.mkdir_all(dir)!
	write_if_changed(os.join_path(dir, 'interception.dll'), embedded_dll.to_bytes())!
	write_if_changed(os.join_path(dir, 'install-interception.exe'), embedded_installer.to_bytes())!
	return dir
}

// driver_files_installed: the installer copies keyboard.sys and mouse.sys to System32\drivers
fn driver_files_installed() bool {
	sys := os.getenv_opt('SystemRoot') or { 'C:\\Windows' }
	drv := os.join_path(sys, 'System32', 'drivers')
	return os.exists(os.join_path(drv, 'keyboard.sys')) && os.exists(os.join_path(drv, 'mouse.sys'))
}

// run_installer runs install-interception.exe /install|/uninstall with UAC and waits for it to finish.
fn run_installer(owner voidptr, arg string) !u32 {
	dir := extract_driver_files()!
	p := win_proc('shell32.dll', 'ShellExecuteExW')
	if p == unsafe { nil } {
		return error('ShellExecuteExW not available')
	}
	exec := unsafe { FnShellExecuteEx(p) }
	mut info := ShellExecInfo{
		cb_size: u32(sizeof(ShellExecInfo))
		mask:    0x40 // SEE_MASK_NOCLOSEPROCESS
		hwnd:    owner
		verb:    wide('runas')
		file:    wide(os.join_path(dir, 'install-interception.exe'))
		params:  wide(arg)
		dir:     wide(dir)
		show:    0 // SW_HIDE
	}
	if exec(&info) == 0 || info.process == unsafe { nil } {
		return error('cancelled (UAC) or the installer could not be started')
	}
	C.WaitForSingleObject(info.process, -1)
	mut code := u32(0)
	C.GetExitCodeProcess(info.process, &code)
	C.CloseHandle(info.process)
	return code
}

// driver_action: runs in a separate thread so the window does not freeze
fn (mut app App) driver_action(install bool) {
	what := if install { 'Installation' } else { 'Uninstallation' }
	app.log('${what} of the Interception driver - confirm the UAC prompt...')
	code := run_installer(app.gui.hwnd, if install { '/install' } else { '/uninstall' }) or {
		app.log('${what}: ${err.msg()}')
		app.set_driver_busy(false)
		return
	}
	state := if driver_files_installed() { 'driver files are present in the system' } else { 'driver files are missing from the system' }
	app.log('${what} finished (code ${code}, ${state}). RESTART the computer for the change to take effect.')
	app.mu.lock()
	app.driver_note = if install { 'installed - restart required' } else { 'uninstalled - restart required' }
	app.mu.unlock()
	app.set_driver_busy(false)
}

fn (mut app App) set_driver_busy(b bool) {
	app.mu.lock()
	app.driver_busy = b
	app.mu.unlock()
}
