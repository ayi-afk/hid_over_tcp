// Console client / example of using the protocol.
//
//   vinput_client --token <UUID> [--host 127.0.0.1] [--port 28700] [--name client] [command ...]
//
// Commands (as arguments separated by ';' or as lines from stdin):
//   tap A 50        - press A, hold for 50 ms (0..65535) and release; does not block later commands
//   press LSHIFT    - press
//   release LSHIFT  - release
//   move 100 -20    - relative mouse move
//   wheel 120       - wheel (120 = one notch), hwheel 120 - horizontal wheel
//   sleep 500       - pause in the stream (server side, delays later commands)
//   reset           - release everything
//   ping            - the server answers with a pong
//   raw 01 41       - raw hex bytes
module main

import flag
import net
import os
import time
import vinput

fn main() {
	mut fp := flag.new_flag_parser(os.args)
	fp.application('vinput_client')
	fp.description('TCP client of the virtual keyboard/mouse')
	fp.skip_executable()
	host := fp.string('host', 0, '127.0.0.1', 'server address')
	port := fp.int('port', 0, vinput.default_port, 'server port')
	name := fp.string('name', 0, 'client', 'client name (1..31 bytes)')
	token_s := fp.string('token', 0, '', 'UUID token (from the server window)')
	rest := fp.finalize() or {
		eprintln(err)
		println(fp.usage())
		exit(1)
	}
	token := vinput.parse_uuid(token_s) or {
		eprintln('Provide --token <UUID>: ${err.msg()}')
		exit(1)
	}
	mut conn := net.dial_tcp('${host}:${port}') or {
		eprintln('Cannot connect to ${host}:${port}: ${err.msg()}')
		exit(2)
	}
	defer {
		conn.close() or {}
	}
	conn.set_read_timeout(3 * time.second)
	conn.write(vinput.enc_hello(name, token) or {
		eprintln(err.msg())
		exit(1)
	}) or {
		eprintln('write: ${err.msg()}')
		exit(2)
	}
	mut ans := []u8{len: 1}
	n := conn.read(mut ans) or {
		eprintln('Server did not answer: ${err.msg()}')
		exit(3)
	}
	if n != 1 || ans[0] != vinput.auth_ok {
		eprintln('Server rejected the connection (wrong token?)')
		exit(3)
	}
	println('Connected to ${host}:${port} as "${name}"')

	mut lines := []string{}
	if rest.len > 0 {
		lines = rest.join(' ').split(';')
	}
	interactive := lines.len == 0
	for {
		line := if interactive {
			os.input_opt('> ') or { break }
		} else {
			if lines.len == 0 {
				break
			}
			lines[0]
		}
		if !interactive {
			lines.delete(0)
		}
		t := line.trim_space()
		if t == '' || t.starts_with('#') {
			continue
		}
		if t in ['quit', 'exit'] {
			break
		}
		data := parse_cmd(t) or {
			eprintln('error: ${err.msg()}')
			continue
		}
		conn.write(data) or {
			eprintln('Connection lost: ${err.msg()}')
			exit(4)
		}
		if t.starts_with('ping') {
			mut pong := []u8{len: 2}
			conn.read(mut pong) or {
				eprintln('no pong')
				continue
			}
			println('pong')
		}
	}
	// give the server a moment to process (e.g. a timed tap) before disconnecting,
	// because on disconnect the server releases the keys held by the client
	time.sleep(700 * time.millisecond)
}

fn parse_cmd(t string) ![]u8 {
	p := t.fields()
	cmd := p[0].to_lower()
	arg := fn [p] (i int) !string {
		if i >= p.len {
			return error('missing argument #${i}')
		}
		return p[i]
	}
	return match cmd {
		'tap' {
			ms := if p.len > 2 { p[2].int() } else { 50 }
			vinput.enc_tap(vinput.key_code(arg(1)!)!, ms)
		}
		'press', 'down' {
			vinput.enc_press(vinput.key_code(arg(1)!)!)
		}
		'release', 'up' {
			vinput.enc_release(vinput.key_code(arg(1)!)!)
		}
		'move' {
			vinput.enc_mouse_move(arg(1)!.int(), arg(2)!.int())
		}
		'wheel' {
			vinput.enc_wheel(arg(1)!.int())
		}
		'hwheel' {
			vinput.enc_hwheel(arg(1)!.int())
		}
		'sleep' {
			vinput.enc_sleep(arg(1)!.int())
		}
		'reset' {
			vinput.enc_release_all()
		}
		'ping' {
			vinput.enc_ping()
		}
		'raw' {
			mut b := []u8{}
			for h in p[1..] {
				b << u8(('0x' + h).u8())
			}
			b
		}
		else {
			error('unknown command: ${cmd}')
		}
	}
}
