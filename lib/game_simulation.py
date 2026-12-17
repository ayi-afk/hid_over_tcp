"""GameSimulation - single-file Python client for the HID-over-TCP virtual keyboard/mouse server.

Copy this file into your project (Python 3.8+, standard library only).

ASYNCHRONOUS, NOTHING WAITS FOR A RESPONSE:
  - the constructor returns immediately; a background thread connects and sends the handshake,
  - every command is put on a queue and the method returns at once,
  - the writer thread writes to the socket without waiting for the server,
  - a reader thread receives the handshake answer and pongs.
You only wait when you call sync() / flush() (or .result() on a future from *_async()).
Background errors (bad token, broken connection): last_error() and the on_error callback.

Taps do NOT block: the server presses the key immediately and schedules the release,
so tap("W", 1000) followed by tap("S", 500) holds W and S at the same time.

Usage:
    from game_simulation import GameSimulation
    g = GameSimulation("127.0.0.1", 28700, "bot-1", "00112233-4455-6677-8899-aabbccddeeff")
    g.on_error = print                 # optional
    g.tap("A", 50)                     # press A for 50 ms (returns at once)
    g.tap("W", 1000); g.tap("S", 500)  # W and S held together
    g.press("LSHIFT"); g.release("LSHIFT")
    g.combo(["LCTRL", "C"], 30)        # Ctrl+C
    g.move(100, -20)                   # relative mouse move
    g.left_click()
    g.wheel(-120)                      # wheel one notch down
    g.type_text("Hello 123", 30)
    g.sync()                           # BLOCKS until the server executed everything sent before
    fut = g.sync_async()               # does NOT block; fut.result() when you need it
    g.close()

Keys can be given by name ('A', '7', 'F5', 'NUM3', 'SPACE', 'LSHIFT', 'LBUTTON', '0x41')
or as a Windows Virtual-Key code (int 0..255).
"""

import collections
import queue
import socket
import struct
import threading
import time
import uuid
from concurrent.futures import Future

__all__ = ["GameSimulation", "key_code"]

KEY_NAMES = {
    "LBUTTON": 0x01, "RBUTTON": 0x02, "MBUTTON": 0x04, "XBUTTON1": 0x05, "XBUTTON2": 0x06,
    "BACKSPACE": 0x08, "TAB": 0x09, "ENTER": 0x0D, "SHIFT": 0x10, "CTRL": 0x11, "ALT": 0x12,
    "PAUSE": 0x13, "CAPSLOCK": 0x14, "ESC": 0x1B, "SPACE": 0x20, "PAGEUP": 0x21,
    "PAGEDOWN": 0x22, "END": 0x23, "HOME": 0x24, "LEFT": 0x25, "UP": 0x26, "RIGHT": 0x27,
    "DOWN": 0x28, "PRINTSCREEN": 0x2C, "INSERT": 0x2D, "DELETE": 0x2E, "LWIN": 0x5B,
    "RWIN": 0x5C, "APPS": 0x5D, "MULTIPLY": 0x6A, "ADD": 0x6B, "SUBTRACT": 0x6D,
    "DECIMAL": 0x6E, "DIVIDE": 0x6F, "NUMLOCK": 0x90, "SCROLLLOCK": 0x91, "LSHIFT": 0xA0,
    "RSHIFT": 0xA1, "LCTRL": 0xA2, "RCTRL": 0xA3, "LALT": 0xA4, "RALT": 0xA5,
    "SEMICOLON": 0xBA, "EQUALS": 0xBB, "COMMA": 0xBC, "MINUS": 0xBD, "PERIOD": 0xBE,
    "SLASH": 0xBF, "GRAVE": 0xC0, "LBRACKET": 0xDB, "BACKSLASH": 0xDC, "RBRACKET": 0xDD,
    "QUOTE": 0xDE,
}

# characters for type_text (US layout): char -> VK, with or without shift
_PLAIN = {" ": 0x20, "\n": 0x0D, "\t": 0x09, "-": 0xBD, "=": 0xBB, "[": 0xDB, "]": 0xDD,
          "\\": 0xDC, ";": 0xBA, "'": 0xDE, ",": 0xBC, ".": 0xBE, "/": 0xBF, "`": 0xC0}
_SHIFTED = {"!": 0x31, "@": 0x32, "#": 0x33, "$": 0x34, "%": 0x35, "^": 0x36, "&": 0x37,
            "*": 0x38, "(": 0x39, ")": 0x30, "_": 0xBD, "+": 0xBB, "{": 0xDB, "}": 0xDD,
            "|": 0xDC, ":": 0xBA, '"': 0xDE, "<": 0xBC, ">": 0xBE, "?": 0xBF, "~": 0xC0}


def key_code(key):
    """Key name or code -> Windows Virtual-Key code (0..255). Raises ValueError."""
    if isinstance(key, int):
        if 0 <= key <= 255:
            return key
        raise ValueError(f"GameSimulation: key code out of range: {key}")
    t = str(key).strip().upper()
    if len(t) == 1 and ("A" <= t <= "Z" or "0" <= t <= "9"):
        return ord(t)
    if t.startswith("0X"):
        try:
            v = int(t[2:], 16)
        except ValueError:
            v = -1
        if 0 <= v <= 255:
            return v
        raise ValueError(f"GameSimulation: bad key code {key!r}")
    if len(t) >= 2 and t[0] == "F" and t[1:].isascii() and t[1:].isdigit() and 1 <= int(t[1:]) <= 24:
        return 0x6F + int(t[1:])
    if len(t) == 4 and t.startswith("NUM") and "0" <= t[3] <= "9":
        return 0x60 + int(t[3])
    if t in KEY_NAMES:
        return KEY_NAMES[t]
    raise ValueError(f"GameSimulation: unknown key {key!r}")


def _be16(v):
    return struct.pack(">H", v & 0xFFFF)


def _clamp16(v):
    return max(-32768, min(32767, int(v)))


def _tap_bytes(code, ms):
    """Up to 630 ms: [0x80|ms/10][code]; longer: [0x40 0x06][u16 ms][0x00][code]."""
    ms = int(ms)
    if ms <= 630:
        return bytes([0x80 | max(0, (ms + 5) // 10), code])
    return bytes([0x40, 0x06]) + _be16(min(ms, 65535)) + bytes([0x00, code])


def _pause_bytes(ms):
    out = b""
    left = max(0, int(ms))
    while left > 0:
        step = min(left, 65535)
        out += bytes([0x40, 0x04]) + _be16(step)
        left -= step
    return out


def _failed(msg):
    f = Future()
    f.set_exception(ConnectionError(msg))
    return f


class GameSimulation:
    def __init__(self, host, port, name, token, *, auto_reconnect=True, timeout=3.0, on_error=None):
        """Returns IMMEDIATELY. Connecting happens in a background thread; commands sent
        earlier wait in the queue. Raises only for bad arguments (name 1..31 bytes, token UUID)."""
        nb = name.encode("utf-8")
        if not 1 <= len(nb) <= 31:
            raise ValueError("GameSimulation: name must be 1..31 bytes")
        try:
            self._token = uuid.UUID(token.strip().strip("{}")).bytes
        except ValueError:
            raise ValueError("GameSimulation: token must be a UUID (32 hex digits)") from None
        self.host = host
        self.port = int(port)
        self.name = name
        self.auto_reconnect = auto_reconnect  # on a broken connection: reconnect and retry the write once
        self.timeout = timeout                # seconds, for connect and writes
        self.on_error = on_error              # called from a background thread: on_error(msg)
        self._name_bytes = nb
        self._q = queue.Queue(maxsize=4096)
        self._lock = threading.Lock()
        self._sock = None          # used only by the writer thread
        self._gen = 0              # connection number
        self._authed = False       # server accepted the token
        self._auth_failed = False  # server rejected the token - no reconnecting until connect()
        self._last_err = ""
        self._pings = collections.deque()  # (future, start, gen), FIFO
        self._batch = None
        self._closed = False
        self._worker = threading.Thread(target=self._run, name="GameSimulation", daemon=True)
        self._worker.start()
        self._q.put(("reconnect", None, None, 0.0))

    # ------------------------------------------------------------------ connection

    def connect(self):
        """Request a reconnect (after the commands already queued). Does not wait."""
        self._enqueue("reconnect")

    def close(self):
        """Send what is left in the queue, stop the thread and close the connection."""
        with self._lock:
            if self._closed:
                return
            self._closed = True
        self._q.put(("stop", None, None, 0.0))
        self._worker.join()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    def is_connected(self):
        """Connected and the server accepted the token."""
        with self._lock:
            return self._authed

    def last_error(self):
        """Last error from the background thread ('' = none)."""
        with self._lock:
            return self._last_err

    def pending(self):
        """How many jobs are waiting in the queue."""
        return self._q.qsize()

    # ------------------------------------------------------------------ keys and buttons

    def press(self, key):
        """Press and hold (the server still releases it after its limit, default 60 s)."""
        self._send(bytes([0x01, key_code(key)]))

    def release(self, key):
        self._send(bytes([0x00, key_code(key)]))

    def tap(self, key, ms=50):
        """Press, hold ms, release. Does NOT delay later commands (server schedules the release).
        Up to 630 ms in 10 ms steps, longer up to 65535 ms with 1 ms precision."""
        self._send(_tap_bytes(key_code(key), ms))

    def combo(self, keys, ms=30):
        """Press all in order, hold ms, release in reverse order (e.g. Ctrl+C). Non-blocking:
        every key is a tap, each earlier key held 10 ms longer per following key."""
        codes = [key_code(k) for k in keys]
        n = len(codes)
        self._send(b"".join(_tap_bytes(c, ms + (n - 1 - i) * 10) for i, c in enumerate(codes)))

    def click(self, button="LBUTTON"):
        self.tap(button, 30)

    def left_click(self):
        self.tap(0x01, 30)

    def right_click(self):
        self.tap(0x02, 30)

    def middle_click(self):
        self.tap(0x04, 30)

    def double_click(self):
        self._send(bytes([0x83, 0x01]) + _pause_bytes(60) + bytes([0x83, 0x01]))

    def release_all(self):
        """Release all keys and buttons (like RESET in the server window)."""
        self._send(bytes([0x40, 0x00]))

    def type_text(self, text, ms_per_key=30):
        """Type text (US layout): letters, digits, space, \\n, \\t and common punctuation.
        Characters go one after another using server-side pauses, so later commands of THIS
        client are delayed while typing - use a second client for parallel actions."""
        out = bytearray()
        hold = max(0, int(ms_per_key))
        for ch in text:
            if "a" <= ch <= "z":
                code, shift = ord(ch) - 32, False
            elif "A" <= ch <= "Z":
                code, shift = ord(ch), True
            elif "0" <= ch <= "9":
                code, shift = ord(ch), False
            elif ch in _PLAIN:
                code, shift = _PLAIN[ch], False
            elif ch in _SHIFTED:
                code, shift = _SHIFTED[ch], True
            else:
                raise ValueError(f"GameSimulation.type_text: unsupported character {ch!r}")
            if shift:
                out += bytes([0x01, 0xA0])
            out += bytes([0x01, code]) + _pause_bytes(hold) + bytes([0x00, code])
            if shift:
                out += bytes([0x00, 0xA0])
            out += _pause_bytes(10)
        self._send(bytes(out))

    # ------------------------------------------------------------------ mouse

    def move(self, dx, dy):
        """Relative move in pixels (large values are split into i16 chunks)."""
        out = bytearray()
        x, y = int(dx), int(dy)
        while True:
            sx, sy = _clamp16(x), _clamp16(y)
            out += bytes([0x40, 0x01]) + _be16(sx) + _be16(sy)
            x -= sx
            y -= sy
            if x == 0 and y == 0:
                break
        self._send(bytes(out))

    def wheel(self, delta):
        """Vertical wheel (120 = one notch up, -120 down)."""
        self._send(bytes([0x40, 0x02]) + _be16(_clamp16(delta)))

    def hwheel(self, delta):
        """Horizontal wheel."""
        self._send(bytes([0x40, 0x03]) + _be16(_clamp16(delta)))

    # ------------------------------------------------------------------ time and sync

    def pause(self, ms):
        """Server-side pause: later commands of this client run later (does not block your code)."""
        self._send(_pause_bytes(ms))

    def sync(self, timeout=None):
        """BLOCKS until the server executed everything sent before. Returns the wait in seconds.
        Raises ConnectionError (or TimeoutError when timeout seconds pass)."""
        return self.sync_async().result(timeout)

    def sync_async(self):
        """Does NOT block. Returns a Future resolved (with seconds waited) when the server has
        executed everything sent before."""
        return self._request("ping")

    def flush(self, timeout=None):
        """BLOCKS until the queue is written to the socket (not waiting for execution)."""
        return self.flush_async().result(timeout)

    def flush_async(self):
        return self._request("flush")

    def begin_batch(self):
        """Commands are collected in a buffer and queued as one chunk by end_batch()."""
        with self._lock:
            self._batch = bytearray()

    def end_batch(self):
        with self._lock:
            data = bytes(self._batch or b"")
            self._batch = None
        if data:
            self._enqueue("data", data)

    def send_raw(self, data):
        """Raw protocol bytes."""
        self._send(bytes(data))

    # ------------------------------------------------------------------ internals

    def _send(self, data):
        with self._lock:
            if self._batch is not None:
                self._batch += data
                return
        self._enqueue("data", data)

    def _enqueue(self, kind, data=None, fut=None):
        with self._lock:
            if self._closed:
                raise ConnectionError("GameSimulation: client is closed")
        self._q.put((kind, data, fut, time.monotonic()))  # waits only if 4096 jobs are queued

    def _request(self, kind):
        fut = Future()
        try:
            self._enqueue(kind, None, fut)
        except ConnectionError as e:
            return _failed(str(e))
        return fut

    def _run(self):
        while True:
            kind, data, fut, start = self._q.get()
            if kind == "stop":
                break
            if kind == "data":
                try:
                    self._write(data)
                except OSError as e:
                    if not self._token_rejected():  # after a rejected token commands are dropped silently
                        self._report(str(e))
            elif kind == "flush":
                fut.set_result(time.monotonic() - start)
            elif kind == "ping":
                # register the wait for a pong and move on - the reader thread receives it
                try:
                    self._ensure_conn()
                except OSError as e:
                    if not self._token_rejected():
                        self._report(str(e))
                    fut.set_exception(ConnectionError(f"GameSimulation.sync: {e}"))
                    continue
                with self._lock:
                    gen = self._gen
                    self._pings.append((fut, start, gen))
                try:
                    self._sock.sendall(b"\x40\x05")
                except OSError as e:
                    self._report(f"GameSimulation: {e}")
                    self._drop_conn()
                    self._fail_pings(gen, str(e))
            elif kind == "reconnect":
                try:
                    self._dial()
                except OSError as e:
                    self._report(f"GameSimulation: cannot connect: {e}")
        self._drop_conn()

    def _dial(self):
        """Connect and send the handshake WITHOUT waiting for the answer (the reader gets it)."""
        self._drop_conn()
        s = socket.create_connection((self.host, self.port), timeout=self.timeout)
        s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        try:
            s.sendall(bytes([len(self._name_bytes)]) + self._name_bytes + self._token)
        except OSError:
            s.close()
            raise
        with self._lock:
            self._gen += 1
            gen = self._gen
            self._auth_failed = False
        self._sock = s
        threading.Thread(target=self._read_loop, args=(s, gen), daemon=True).start()

    def _drop_conn(self):
        s, self._sock = self._sock, None
        if s is not None:
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            s.close()
        with self._lock:
            self._authed = False

    def _read_loop(self, s, gen):
        """Reader thread of one connection: handshake answer, then pongs."""
        def read_exact(n):
            buf = b""
            while len(buf) < n:
                try:
                    chunk = s.recv(n - len(buf))
                except socket.timeout:
                    continue
                except OSError:
                    return None
                if not chunk:
                    return None
                buf += chunk
            return buf

        ans = read_exact(1)
        if ans is None:
            self._fail_pings(gen, "connection closed before handshake")
            return
        if ans != b"\x01":
            with self._lock:
                self._auth_failed = True
            self._report("GameSimulation: server rejected the connection (bad token?)")
            self._fail_pings(gen, "server rejected the token")
            return
        with self._lock:
            if gen == self._gen:
                self._authed = True
        while True:
            pong = read_exact(2)
            if pong is None:
                break
            if pong != b"\x40\x05":
                continue
            with self._lock:
                item = self._pings.popleft() if self._pings and self._pings[0][2] == gen else None
            if item is not None:
                fut, start, _ = item
                fut.set_result(time.monotonic() - start)
        self._fail_pings(gen, "connection lost")

    def _fail_pings(self, gen, why):
        """Pings sent over this connection will never get a pong."""
        with self._lock:
            failed = [p for p in self._pings if p[2] == gen]
            self._pings = collections.deque(p for p in self._pings if p[2] != gen)
        for fut, _, _ in failed:
            fut.set_exception(ConnectionError(f"GameSimulation.sync: {why}"))

    def _token_rejected(self):
        with self._lock:
            return self._auth_failed

    def _ensure_conn(self):
        if self._sock is not None:
            return
        if self._token_rejected():
            raise ConnectionError("GameSimulation: server rejected the token - fix it and call connect()")
        if not self.auto_reconnect:
            raise ConnectionError("GameSimulation: not connected")
        self._dial()

    def _write(self, data):
        self._ensure_conn()
        try:
            self._sock.sendall(data)
        except OSError:
            self._drop_conn()
            self._ensure_conn()
            self._sock.sendall(data)

    def _report(self, msg):
        with self._lock:
            self._last_err = msg
            cb = self.on_error
        if cb is not None:
            try:
                cb(msg)
            except Exception:
                pass
