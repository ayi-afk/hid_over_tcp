"""Example: python examples/example.py <TOKEN> [host] [port]
(or set the VINPUT_TOKEN environment variable)."""
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
from game_simulation import GameSimulation  # noqa: E402

token = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("VINPUT_TOKEN", "")
host = sys.argv[2] if len(sys.argv) > 2 else "127.0.0.1"
port = int(sys.argv[3]) if len(sys.argv) > 3 else 28700

with GameSimulation(host, port, "example-py", token, on_error=lambda m: print("[error]", m)) as g:
    print("Focus the target window - starting in 3 s...")
    time.sleep(3)

    # W and S are held at the same time: S is released after 0.5 s, W after 1 s
    g.tap("W", 1000)
    time.sleep(0.01)
    g.tap("S", 500)

    g.move(100, 0)            # mouse 100 px to the right
    g.wheel(-120)             # wheel one notch down
    g.combo(["LSHIFT", "A"], 30)

    waited = g.sync()         # the only call that waits for the server
    print(f"server executed everything, sync took {waited * 1000:.0f} ms")
    time.sleep(1.1)           # keep the connection until the taps end (disconnecting releases keys)
