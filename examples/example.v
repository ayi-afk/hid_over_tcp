// Example: v run examples/example.v <TOKEN> [host] [port]
// (or set the VINPUT_TOKEN environment variable). Run it from the repository root,
// so that `import lib` finds lib/game_simulation.v.
module main

import os
import time
import lib

fn main() {
	token := if os.args.len > 1 { os.args[1] } else { os.getenv('VINPUT_TOKEN') }
	host := if os.args.len > 2 { os.args[2] } else { '127.0.0.1' }
	port := if os.args.len > 3 { os.args[3].int() } else { 28700 }

	mut g := lib.GameSimulation.new(host, port, 'example-v', token) or {
		eprintln(err)
		exit(1)
	}
	defer {
		g.close()
	}
	g.on_error = fn (msg string) {
		eprintln('[error] ${msg}')
	}
	println('Focus the target window - starting in 3 s...')
	time.sleep(3 * time.second)

	// W and S are held at the same time: S is released after 0.5 s, W after 1 s
	g.tap('W', 1000) or { eprintln(err) }
	time.sleep(10 * time.millisecond)
	g.tap('S', 500) or { eprintln(err) }

	g.move(100, 0) or { eprintln(err) } // mouse 100 px to the right
	g.wheel(-120) or { eprintln(err) } // wheel one notch down
	g.combo(['LSHIFT', 'A'], 30) or { eprintln(err) }

	// the only call that waits for the server
	waited := g.sync() or {
		eprintln(err)
		return
	}
	println('server executed everything, sync took ${waited.milliseconds()} ms')
	time.sleep(1100 * time.millisecond) // keep the connection until the taps end (disconnecting releases keys)
}
