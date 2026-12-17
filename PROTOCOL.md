# HID over TCP – wire protocol

Binary protocol over plain TCP. Default port **28700**. All multi-byte numbers are
**big-endian**. A client is one TCP connection; many clients may be connected at once.

## 1. Handshake (client → server)

Sent once, right after connecting:

```
[N: u8, 1..31][name: N bytes UTF-8][token: 16 bytes]
```

- `name` – shown in the server's client table and log.
- `token` – the UUID from the server window as 16 raw bytes, in the order of its text form
  (`f968c9a0-9908-47ab-...` → `F9 68 C9 A0 99 08 47 AB ...`).

The server answers with **one byte**:

| byte   | meaning |
|--------|---------|
| `0x01` | accepted – the command stream may follow |
| `0x00` | rejected (bad token / bad header) – the server closes the connection |

The handshake must arrive within **5 s**. Commands may be sent right after the handshake,
without waiting for the answer: the server reads them only after accepting the token.

## 2. Command stream (client → server)

A stream of 16-bit words `[hi][lo]`. Extended commands carry extra bytes after the word.

`lo` is a Windows **Virtual-Key** code (`0x01..0xFE`). Mouse buttons:
`0x01` left, `0x02` right, `0x04` middle, `0x05` X1, `0x06` X2.

| `hi` bits    | command |
|--------------|---------|
| `0000 0001`  | **press** `lo` (held until released) |
| `0000 0000`  | **release** `lo` |
| `10DD DDDD`  | **tap** `lo`: press now, release after `D × 10 ms` (0..630 ms) |
| `0100 0000`  | **extended** command, `lo` = opcode, arguments follow |
| anything else (`0x02..0x3F`, `0x41..0x7F`, `0xC0..0xFF`) | invalid – the server disconnects the client |

### Extended commands (`hi = 0x40`)

| opcode | arguments | bytes total | meaning |
|--------|-----------|-------------|---------|
| `0x00` | – | 2 | release everything (like RESET in the window) |
| `0x01` | `i16 dx`, `i16 dy` | 6 | relative mouse move |
| `0x02` | `i16 delta` | 4 | vertical wheel (120 = one notch up) |
| `0x03` | `i16 delta` | 4 | horizontal wheel |
| `0x04` | `u16 ms` | 4 | **sleep** – delays the following commands of this client |
| `0x05` | – | 2 | **ping** – the server answers `40 05` |
| `0x06` | `u16 ms`, `0x00`, `u8 code` | 6 | **long tap**: like tap, 0..65535 ms with 1 ms precision |

An unknown opcode, or a non-zero byte where `0x00` is required, is invalid: the server
disconnects the client and writes the reason to its log.

## 3. Timing rules

- **Every command runs as soon as it arrives.** Taps do not delay later commands: the key is
  pressed immediately and its release is scheduled. Several keys can be down at once, as on a
  real keyboard:

  ```
  86 57          tap W 600 ms   (0x80 | 60)
  9E 53          tap S 300 ms   (0x80 | 30)  -> S goes down right after W
  ```

  W is down 0..600 ms and S is down 0..300 ms.
- A new tap or press of a key that is already down moves its release time: the last command
  wins. An explicit **press** cancels the release scheduled by an earlier tap.
- Only **sleep** (`40 04`) delays later commands, and only for the client that sent it.
  Other clients are not affected.
- **Ping** is answered after all earlier commands of that client have been executed. Pongs
  come back in order, so a ping works as a "sync" barrier.

## 4. Safety rules (server side)

- A key held longer than *Max hold* (default 60 s) is released by the watchdog.
- When a client disconnects or is kicked, the keys it holds are released, including the ones
  waiting for a scheduled tap release.
- RESET in the window, or `40 00` from any client, releases everything.

## 5. Server → client traffic

Only the handshake answer (`01` / `00`) and pongs (`40 05`). Nothing else.

## 6. Example session (hex)

```
client: 05 62 6F 74 2D 31  F9 68 C9 A0 99 08 47 AB 9A AC 65 00 97 C2 3A 75   hello "bot-1" + token
server: 01                                                                   accepted
client: 81 41                tap A 10 ms
client: 01 A0  00 A0         press + release LSHIFT
client: 40 01 00 64 FF EC    mouse move dx=100 dy=-20
client: 40 02 FF 88          wheel -120 (one notch down)
client: 40 06 07 D0 00 57    tap W 2000 ms
client: 40 05                ping
server: 40 05                pong (everything above executed)
```

## 7. Virtual-Key codes (most used)

| key | code | key | code | key | code |
|-----|------|-----|------|-----|------|
| `A`..`Z` | `0x41..0x5A` | `0`..`9` | `0x30..0x39` | `F1`..`F24` | `0x70..0x87` |
| `NUM0`..`NUM9` | `0x60..0x69` | `BACKSPACE` | `0x08` | `TAB` | `0x09` |
| `ENTER` | `0x0D` | `ESC` | `0x1B` | `SPACE` | `0x20` |
| `PAGEUP` | `0x21` | `PAGEDOWN` | `0x22` | `END` | `0x23` |
| `HOME` | `0x24` | `LEFT` | `0x25` | `UP` | `0x26` |
| `RIGHT` | `0x27` | `DOWN` | `0x28` | `INSERT` | `0x2D` |
| `DELETE` | `0x2E` | `LSHIFT` | `0xA0` | `RSHIFT` | `0xA1` |
| `LCTRL` | `0xA2` | `RCTRL` | `0xA3` | `LALT` | `0xA4` |
| `RALT` | `0xA5` | `LWIN` | `0x5B` | `CAPSLOCK` | `0x14` |
| `LBUTTON` | `0x01` | `RBUTTON` | `0x02` | `MBUTTON` | `0x04` |
| `XBUTTON1` | `0x05` | `XBUTTON2` | `0x06` | `PRINTSCREEN` | `0x2C` |

The full list of names accepted by the clients is in `lib/` and `vinput/keys.v`.
