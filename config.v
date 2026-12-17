module main

import os
import json
import rand
import vinput

struct Config {
mut:
	port           int    = vinput.default_port
	localhost_only bool   = true
	token          string
	max_hold_sec   int = 60
	// which Interception device to send through: 1..10, 0 = first detected (list in the log)
	keyboard_device int
	mouse_device    int
}

fn config_path() string {
	return os.join_path(os.dir(os.executable()), 'vinput_config.json')
}

// load_config: loads the config; on first start generates a UUID token and saves the file.
fn load_config(path string) Config {
	mut cfg := Config{}
	if os.exists(path) {
		text := os.read_file(path) or { '' }
		cfg = json.decode(Config, text) or { Config{} }
	}
	mut dirty := !os.exists(path)
	if _ := vinput.parse_uuid(cfg.token) {
		cfg.token = cfg.token.trim_space().to_lower()
	} else {
		cfg.token = rand.uuid_v4()
		dirty = true
	}
	if cfg.port < 1 || cfg.port > 65535 {
		cfg.port = vinput.default_port
	}
	if cfg.max_hold_sec < 1 {
		cfg.max_hold_sec = 60
	}
	if cfg.keyboard_device < 0 || cfg.keyboard_device > 10 {
		cfg.keyboard_device = 0
	}
	if cfg.mouse_device < 0 || cfg.mouse_device > 10 {
		cfg.mouse_device = 0
	}
	// always save the normalized file so it contains all fields (including new ones)
	if dirty || os.read_file(path) or { '' } != json.encode_pretty(cfg) {
		save_config(path, cfg) or {}
	}
	return cfg
}

fn save_config(path string, cfg Config) ! {
	os.write_file(path, json.encode_pretty(cfg))!
}
