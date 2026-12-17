# HID over TCP – virtual keyboard and mouse (via Interception)

A Windows program written in V. It accepts TCP connections and turns the received command
stream into key presses, mouse buttons, mouse moves and wheel. Input reaches the system
**only through the Interception driver**, i.e. as hardware events of a HID device.
SendInput is not used.

- Every command runs **as soon as it arrives**. Taps never wait for each other, so several keys
  can be down at once, like on a real keyboard.
- Many clients at once, each identified by a name. Token (UUID) authentication.
  Localhost-only or any-host mode.
- Ready-made clients for **Python, JavaScript (Node) and V** in [`lib/`](lib), with
  examples in [`examples/`](examples).
- Wire protocol: **[PROTOCOL.md](PROTOCOL.md)**.

## Quick start

1. `.\build.ps1` builds `bin\vinput_server.exe` and `bin\vinput_client.exe` (needs the V compiler).
2. Run `bin\vinput_server.exe` and click **Install driver**. A UAC prompt appears.
   Then **restart the computer**. Instead of the button you can use
   `install_intercept.bat` / `uninstall_intercept.bat`.
3. After the restart the driver line in the window reads
   `HID via Interception: keyboard N, mouse M`.
4. Copy the token (**Copy** button) and connect a client:
   ```powershell
   python examples\example.py <TOKEN>
   node examples\example.js <TOKEN>
   v run examples\example.v <TOKEN>
   bin\vinput_client.exe --token <TOKEN> --name test "sleep 3000; tap A 50; move 100 0"
   ```

## Client libraries (`lib/`)

Single files with the same API (`GameSimulation`). Copy one into your project:

| file | language | notes |
|------|----------|-------|
| [`lib/game_simulation.py`](lib/game_simulation.py) | Python 3.8+ | stdlib only; `sync()` blocks, `sync_async()` returns a `Future` |
| [`lib/game_simulation.js`](lib/game_simulation.js) | Node 14+ | no dependencies; `await g.sync()` |
| [`lib/game_simulation.v`](lib/game_simulation.v) | V | `module lib`; change it to your module name when copying |

**Nothing waits for the server:**
- the constructor returns immediately and connects in the background;
- commands are queued or written at once;
- the handshake answer and pongs are read by a background reader.

You only wait when you call `sync()` (all earlier commands executed) or `flush()` (written to
the socket). Errors from the background go to `on_error` / `onError` and `last_error()`.

```python
g = GameSimulation("127.0.0.1", 28700, "bot-1", TOKEN)
g.tap("W", 1000)          # W down for 1 s
g.tap("S", 500)           # S down right away, released after 0.5 s
g.combo(["LCTRL", "C"], 30)
g.move(100, -20); g.wheel(-120); g.left_click()
g.sync()                  # wait until the server executed everything
```

Methods:
- keys: `press`, `release`, `tap(key, ms)`, `combo(keys, ms)`, `type_text(text, ms)`, `release_all`;
- mouse: `click`, `left_click`, `right_click`, `middle_click`, `double_click`, `move(dx, dy)`, `wheel`, `hwheel`;
- timing: `pause(ms)` (server-side sleep: it delays the later commands of this client), `sync`, `flush`;
- other: `begin_batch` / `end_batch`, `send_raw`, `connect`, `close`, `is_connected`, `last_error`.

The JS methods use camelCase (`leftClick`, `typeText`, ...).

## How Interception works

- The installer adds two signed kernel drivers, `keyboard.sys` and `mouse.sys`, as filters in
  the stack of **every** keyboard and mouse. The filter sits between the HID driver
  (`kbdhid`/`mouhid`) and the class driver (`kbdclass`/`mouclass`).
- `interception_send()` hands a packet (scancode, or mouse move and buttons) to the class driver
  as if it came from a physical device. Raw Input, DirectInput and window messages see it as
  hardware input, without the "injected" flag.
- No new device is created. The program sends through **one** chosen keyboard and **one**
  mouse, so nothing is doubled. Physical input passes through unchanged, because the program
  does not intercept anything.
- Choose the devices in the window (**Keyboard** / **Mouse**). **Auto** picks the first physical
  device and skips virtual ones such as `HID\VMulti`. The choice is saved in `vinput_config.json`
  (`keyboard_device` / `mouse_device`).
- `interception.dll` and `install-interception.exe` are **embedded in the exe** and extracted to
  `%TEMP%\vinput_interception`. The originals are in `third_party/interception` (release v1.0.1).
- Limitations:
  - install and uninstall need administrator rights and a restart;
  - known bug: after many USB plug/unplug cycles, new devices may stop working until a restart;
  - LGPL, non-commercial use only (`third_party/interception/licenses`);
  - some games with anti-cheat refuse to start while the driver is loaded.

## The window

- Listening status, number of clients, driver state, **Install driver** / **Uninstall**.
- **Keyboard** / **Mouse**: the device used for sending. A change applies immediately.
- **Port** and **Localhost only**: checked = `127.0.0.1`, unchecked = `0.0.0.0` (any host).
  The switch applies immediately: it restarts listening and disconnects clients.
- **Token (UUID)**: generated once on first start and saved. It can be edited and saved with
  **Save settings**, regenerated (**New UUID**) or copied (**Copy**).
- **Max hold [s]**: the watchdog releases a key held longer than this. Default 60 s.
- **RESET**: releases all keys and buttons. This covers the ones tracked by the program and
  anything Windows sees as down.
- **Client table**: ID, name, IP:port, connection time, command count and held keys.
  **Kick selected** and **Kick all** buttons.
- **Test – send to self**: the window connects over TCP to `127.0.0.1` as client `self-test` and
  sends a tap, press, release, mouse move or wheel. **Delay [s]** gives you time to switch to
  the target window.
- The log is shown in the window and written to `vinput.log` next to the exe.

When a client disconnects or is kicked, the keys it held are released.

## Console client

```
vinput_client --token <UUID> [--host 127.0.0.1] [--port 28700] [--name client] ["cmd; cmd ..."]
```
Without commands it reads them interactively from stdin. Commands: `tap A 50`,
`press LSHIFT`, `release LSHIFT`, `move 100 -20`, `wheel 120`, `hwheel 120`, `sleep 500`,
`reset`, `ping`, `raw 01 41`. Keys are given as `A`, `7`, `F5`, `NUM3`, `SPACE`, `ENTER`,
`LBUTTON`, `0x41` and so on (full list in `vinput/keys.v`).

## Layout

| path | contents |
|------|----------|
| `main.v` | program start, threads |
| `server.v` | TCP listener, handshake, clients, kicking, tap release scheduler, watchdog, "send to self" |
| `input.v` | Interception: loading, device choice, scancodes, held-key tracking |
| `driver.v` | embedded driver files, install/uninstall with UAC |
| `gui.v`, `win32.c.v` | Win32 window |
| `config.v` | `vinput_config.json` (port, localhost_only, token, max_hold_sec, keyboard_device, mouse_device) |
| `vinput/` | protocol and key names (shared by server and console client) + tests |
| `lib/` | client libraries: Python, JavaScript, V |
| `examples/` | examples for each client library |
| `tools/client/` | console client |
| `third_party/interception/` | Interception v1.0.1 (DLL, installer, header, licenses) |
| `PROTOCOL.md` | wire protocol |
