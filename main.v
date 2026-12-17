// Virtual keyboard and mouse controlled over TCP.
// Input reaches the system exclusively through the Interception HID filter driver.
module main

import os
import time

fn main() {
	// only one instance per user session (a second one could not take the port anyway)
	C.CreateMutexW(unsafe { nil }, 0, wide('Local\\vinput_server_single_instance'))
	if C.GetLastError() == 183 { // ERROR_ALREADY_EXISTS
		if '--nogui' !in os.args {
			msg_box(unsafe { nil }, 'The program is already running (check the taskbar).', 'Virtual keyboard and mouse')
		}
		exit(1)
	}
	cfg_path := config_path()
	cfg := load_config(cfg_path)
	mut app := &App{
		cfg:      cfg
		cfg_path: cfg_path
		engine:   new_engine(cfg.keyboard_device, cfg.mouse_device)
	}
	app.log_path = os.join_path(os.dir(cfg_path), 'vinput.log')
	// log is appended to; above 1 MB the old one is moved to vinput.log.1
	if os.exists(app.log_path) && os.file_size(app.log_path) > 1024 * 1024 {
		os.mv(app.log_path, app.log_path + '.1', overwrite: true) or {}
	}
	app.log('==================== Start. Config: ${cfg_path}')
	app.log('Input: ${app.engine.description()}')
	if app.engine.ok {
		app.log('Detected devices (choose via keyboard_device / mouse_device in ${os.file_name(cfg_path)}):')
		for d in app.engine.ic.devices {
			app.log('    ${d}')
		}
		app.log('Sending via keyboard: ${app.engine.ic.kbd_id}')
		app.log('Sending via mouse: ${app.engine.ic.mouse_id}')
	}
	spawn app.server_loop()
	spawn app.watchdog_loop()
	timer_1ms()
	spawn app.release_loop()
	if '--nogui' in os.args {
		// windowless mode (tests / service): runs until the process is killed
		for {
			time.sleep(time.second)
		}
	}
	app.run_gui()
	app.mu.lock()
	app.quit = true
	app.mu.unlock()
	app.self_close()
	n := app.engine.release_all()
	app.log('Shutting down, released ${n}')
	time.sleep(300 * time.millisecond)
}
