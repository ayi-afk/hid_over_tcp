// GameSimulation - single-file Node.js client for the HID-over-TCP virtual keyboard/mouse server.
// Copy this file into your project (Node 14+, no dependencies). CommonJS:
//   const { GameSimulation } = require('./game_simulation.js');
//
// ASYNCHRONOUS, NOTHING WAITS FOR A RESPONSE:
//  - the constructor returns immediately and starts connecting,
//  - every command is written to the socket at once (Node buffers it while connecting),
//  - the handshake answer and pongs are handled by the socket's 'data' handler.
// You only wait when you `await g.sync()` / `await g.flush()`.
// Background errors (bad token, broken connection): g.lastError() and the onError callback.
//
// Taps do NOT block: the server presses the key immediately and schedules the release,
// so tap('W', 1000) followed by tap('S', 500) holds W and S at the same time.
//
// Usage:
//   const g = new GameSimulation('127.0.0.1', 28700, 'bot-1', 'f968c9a0-9908-47ab-9aac-650097c23a75');
//   g.onError = (msg) => console.error(msg);   // optional
//   g.tap('A', 50);                  // press A for 50 ms (returns at once)
//   g.tap('W', 1000); g.tap('S', 500); // W and S held together
//   g.combo(['LCTRL', 'C'], 30);     // Ctrl+C
//   g.move(100, -20);                // relative mouse move
//   g.leftClick();
//   g.wheel(-120);                   // wheel one notch down
//   g.typeText('Hello 123', 30);
//   await g.sync();                  // resolves when the server executed everything sent before
//   await g.close();
//
// Keys can be given by name ('A', '7', 'F5', 'NUM3', 'SPACE', 'LSHIFT', 'LBUTTON', '0x41')
// or as a Windows Virtual-Key code (number 0..255).
'use strict';

const net = require('net');

const KEY_NAMES = {
  LBUTTON: 0x01, RBUTTON: 0x02, MBUTTON: 0x04, XBUTTON1: 0x05, XBUTTON2: 0x06,
  BACKSPACE: 0x08, TAB: 0x09, ENTER: 0x0d, SHIFT: 0x10, CTRL: 0x11, ALT: 0x12,
  PAUSE: 0x13, CAPSLOCK: 0x14, ESC: 0x1b, SPACE: 0x20, PAGEUP: 0x21, PAGEDOWN: 0x22,
  END: 0x23, HOME: 0x24, LEFT: 0x25, UP: 0x26, RIGHT: 0x27, DOWN: 0x28,
  PRINTSCREEN: 0x2c, INSERT: 0x2d, DELETE: 0x2e, LWIN: 0x5b, RWIN: 0x5c, APPS: 0x5d,
  MULTIPLY: 0x6a, ADD: 0x6b, SUBTRACT: 0x6d, DECIMAL: 0x6e, DIVIDE: 0x6f,
  NUMLOCK: 0x90, SCROLLLOCK: 0x91, LSHIFT: 0xa0, RSHIFT: 0xa1, LCTRL: 0xa2, RCTRL: 0xa3,
  LALT: 0xa4, RALT: 0xa5, SEMICOLON: 0xba, EQUALS: 0xbb, COMMA: 0xbc, MINUS: 0xbd,
  PERIOD: 0xbe, SLASH: 0xbf, GRAVE: 0xc0, LBRACKET: 0xdb, BACKSLASH: 0xdc,
  RBRACKET: 0xdd, QUOTE: 0xde,
};

// characters for typeText (US layout)
const PLAIN = { ' ': 0x20, '\n': 0x0d, '\t': 0x09, '-': 0xbd, '=': 0xbb, '[': 0xdb, ']': 0xdd,
  '\\': 0xdc, ';': 0xba, "'": 0xde, ',': 0xbc, '.': 0xbe, '/': 0xbf, '`': 0xc0 };
const SHIFTED = { '!': 0x31, '@': 0x32, '#': 0x33, $: 0x34, '%': 0x35, '^': 0x36, '&': 0x37,
  '*': 0x38, '(': 0x39, ')': 0x30, _: 0xbd, '+': 0xbb, '{': 0xdb, '}': 0xdd, '|': 0xdc,
  ':': 0xba, '"': 0xde, '<': 0xbc, '>': 0xbe, '?': 0xbf, '~': 0xc0 };

/** Key name or code -> Windows Virtual-Key code (0..255). Throws on unknown keys. */
function keyCode(key) {
  if (typeof key === 'number') {
    if (Number.isInteger(key) && key >= 0 && key <= 255) return key;
    throw new Error(`GameSimulation: key code out of range: ${key}`);
  }
  const t = String(key).trim().toUpperCase();
  if (/^[A-Z0-9]$/.test(t)) return t.charCodeAt(0);
  if (/^0X[0-9A-F]{1,2}$/.test(t)) return parseInt(t.slice(2), 16);
  let m = /^F([0-9]{1,2})$/.exec(t);
  if (m && +m[1] >= 1 && +m[1] <= 24) return 0x6f + +m[1];
  m = /^NUM([0-9])$/.exec(t);
  if (m) return 0x60 + +m[1];
  if (Object.prototype.hasOwnProperty.call(KEY_NAMES, t)) return KEY_NAMES[t];
  throw new Error(`GameSimulation: unknown key "${key}"`);
}

const clamp16 = (v) => Math.max(-32768, Math.min(32767, Math.trunc(v)));
const be16 = (v) => [(v >> 8) & 0xff, v & 0xff];

/** Up to 630 ms: [0x80|ms/10][code]; longer: [0x40 0x06][u16 ms][0x00][code]. */
function tapBytes(code, ms) {
  ms = Math.trunc(ms);
  if (ms <= 630) return [0x80 | Math.max(0, Math.floor((ms + 5) / 10)), code];
  return [0x40, 0x06, ...be16(Math.min(ms, 65535)), 0x00, code];
}

function pauseBytes(ms) {
  const out = [];
  let left = Math.max(0, Math.trunc(ms));
  while (left > 0) {
    const step = Math.min(left, 65535);
    out.push(0x40, 0x04, ...be16(step));
    left -= step;
  }
  return out;
}

function parseUuid(s) {
  const h = String(s).trim().replace(/^\{|\}$/g, '').replace(/-/g, '').toLowerCase();
  if (!/^[0-9a-f]{32}$/.test(h)) throw new Error('GameSimulation: token must be a UUID (32 hex digits)');
  return Buffer.from(h, 'hex');
}

class GameSimulation {
  /**
   * Returns IMMEDIATELY and starts connecting. Throws only for bad arguments
   * (name 1..31 bytes, token UUID).
   * options: { autoReconnect = true, timeout = 3000 (ms, connect), onError = null }
   */
  constructor(host, port, name, token, { autoReconnect = true, timeout = 3000, onError = null } = {}) {
    const nb = Buffer.from(name, 'utf8');
    if (nb.length < 1 || nb.length > 31) throw new Error('GameSimulation: name must be 1..31 bytes');
    this.host = host;
    this.port = port;
    this.name = name;
    this.autoReconnect = autoReconnect; // on a closed connection the next command reconnects
    this.timeout = timeout;
    this.onError = onError;             // onError(msg)
    this._hello = Buffer.concat([Buffer.from([nb.length]), nb, parseUuid(token)]);
    this._sock = null;
    this._gen = 0;            // connection number
    this._authed = false;     // server accepted the token
    this._authFailed = false; // server rejected the token - no reconnecting until connect()
    this._lastErr = '';
    this._pings = [];         // { resolve, reject, start, gen }, FIFO
    this._batch = null;
    this._closed = false;
    this._dial();
  }

  // ---------------------------------------------------------------- connection

  /** Reconnect (also after a rejected token). Does not wait. */
  connect() {
    this._checkOpen();
    this._dial();
  }

  /** Sends what was written, closes the connection. Resolves when the socket is closed. */
  close() {
    this._closed = true;
    const s = this._sock;
    this._sock = null;
    this._authed = false;
    if (!s || s.destroyed) return Promise.resolve();
    return new Promise((resolve) => {
      s.once('close', () => resolve());
      s.end();
    });
  }

  /** Connected and the server accepted the token. */
  isConnected() { return this._authed; }

  /** Last background error ('' = none). */
  lastError() { return this._lastErr; }

  // ---------------------------------------------------------------- keys and buttons

  /** Press and hold (the server still releases it after its limit, default 60 s). */
  press(key) { this._send([0x01, keyCode(key)]); }

  release(key) { this._send([0x00, keyCode(key)]); }

  /** Press, hold ms, release. Does NOT delay later commands (server schedules the release).
   *  Up to 630 ms in 10 ms steps, longer up to 65535 ms with 1 ms precision. */
  tap(key, ms = 50) { this._send(tapBytes(keyCode(key), ms)); }

  /** Press all in order, hold ms, release in reverse order (e.g. Ctrl+C). Non-blocking:
   *  every key is a tap, each earlier key held 10 ms longer per following key. */
  combo(keys, ms = 30) {
    const codes = keys.map(keyCode);
    const out = [];
    codes.forEach((c, i) => out.push(...tapBytes(c, ms + (codes.length - 1 - i) * 10)));
    this._send(out);
  }

  click(button = 'LBUTTON') { this.tap(button, 30); }
  leftClick() { this.tap(0x01, 30); }
  rightClick() { this.tap(0x02, 30); }
  middleClick() { this.tap(0x04, 30); }
  doubleClick() { this._send([0x83, 0x01, ...pauseBytes(60), 0x83, 0x01]); }

  /** Release all keys and buttons (like RESET in the server window). */
  releaseAll() { this._send([0x40, 0x00]); }

  /** Type text (US layout): letters, digits, space, \n, \t and common punctuation.
   *  Characters go one after another using server-side pauses, so later commands of THIS
   *  client are delayed while typing - use a second client for parallel actions. */
  typeText(text, msPerKey = 30) {
    const out = [];
    const hold = Math.max(0, Math.trunc(msPerKey));
    for (const ch of text) {
      let code;
      let shift = false;
      if (ch >= 'a' && ch <= 'z') code = ch.charCodeAt(0) - 32;
      else if (ch >= 'A' && ch <= 'Z') { code = ch.charCodeAt(0); shift = true; }
      else if (ch >= '0' && ch <= '9') code = ch.charCodeAt(0);
      else if (ch in PLAIN) code = PLAIN[ch];
      else if (ch in SHIFTED) { code = SHIFTED[ch]; shift = true; }
      else throw new Error(`GameSimulation.typeText: unsupported character ${JSON.stringify(ch)}`);
      if (shift) out.push(0x01, 0xa0);
      out.push(0x01, code, ...pauseBytes(hold), 0x00, code);
      if (shift) out.push(0x00, 0xa0);
      out.push(...pauseBytes(10));
    }
    this._send(out);
  }

  // ---------------------------------------------------------------- mouse

  /** Relative move in pixels (large values are split into i16 chunks). */
  move(dx, dy) {
    const out = [];
    let x = Math.trunc(dx);
    let y = Math.trunc(dy);
    for (;;) {
      const sx = clamp16(x);
      const sy = clamp16(y);
      out.push(0x40, 0x01, ...be16(sx), ...be16(sy));
      x -= sx;
      y -= sy;
      if (x === 0 && y === 0) break;
    }
    this._send(out);
  }

  /** Vertical wheel (120 = one notch up, -120 down). */
  wheel(delta) { this._send([0x40, 0x02, ...be16(clamp16(delta))]); }

  /** Horizontal wheel. */
  hwheel(delta) { this._send([0x40, 0x03, ...be16(clamp16(delta))]); }

  // ---------------------------------------------------------------- time and sync

  /** Server-side pause: later commands of this client run later (does not block your code). */
  pause(ms) { this._send(pauseBytes(ms)); }

  /** Resolves (with ms waited) when the server executed everything sent before.
   *  Rejects when the connection is lost or the token is rejected. */
  sync() {
    const start = Date.now();
    try {
      this._checkOpen();
      this._ensureConn();
    } catch (e) {
      return Promise.reject(new Error(`GameSimulation.sync: ${e.message}`));
    }
    return new Promise((resolve, reject) => {
      this._pings.push({ resolve, reject, start, gen: this._gen });
      this._sock.write(Buffer.from([0x40, 0x05]));
    });
  }

  /** Resolves when everything written so far has been handed to the OS (not executed). */
  flush() {
    const s = this._sock;
    if (!s || s.destroyed) return Promise.resolve();
    return new Promise((resolve) => s.write(Buffer.alloc(0), () => resolve()));
  }

  /** Commands are collected in a buffer and sent as one chunk by endBatch(). */
  beginBatch() { this._batch = []; }

  endBatch() {
    const data = this._batch || [];
    this._batch = null;
    if (data.length) this._write(Buffer.from(data));
  }

  /** Raw protocol bytes (array or Buffer). */
  sendRaw(data) { this._send(Array.from(data)); }

  // ---------------------------------------------------------------- internals

  _checkOpen() {
    if (this._closed) throw new Error('GameSimulation: client is closed');
  }

  _send(bytes) {
    this._checkOpen();
    if (this._batch) {
      this._batch.push(...bytes);
      return;
    }
    this._write(Buffer.from(bytes));
  }

  _write(buf) {
    try {
      this._ensureConn();
    } catch (e) {
      if (!this._authFailed) this._report(e.message); // after a rejected token: dropped silently
      return;
    }
    this._sock.write(buf);
  }

  _ensureConn() {
    if (this._sock && !this._sock.destroyed) return;
    if (this._authFailed) throw new Error('GameSimulation: server rejected the token - fix it and call connect()');
    if (!this.autoReconnect) throw new Error('GameSimulation: not connected');
    this._dial();
  }

  _dial() {
    if (this._sock) this._sock.destroy();
    const gen = ++this._gen;
    this._authed = false;
    this._authFailed = false;
    const s = net.createConnection({ host: this.host, port: this.port, noDelay: true });
    this._sock = s;
    let rx = Buffer.alloc(0);
    let handshakeDone = false;
    const timer = setTimeout(() => {
      if (s.connecting) s.destroy(new Error(`connect timeout (${this.timeout} ms)`));
    }, this.timeout);
    s.once('connect', () => clearTimeout(timer));
    s.on('data', (chunk) => {
      rx = rx.length ? Buffer.concat([rx, chunk]) : chunk;
      if (!handshakeDone) {
        handshakeDone = true;
        const ok = rx[0] === 0x01;
        rx = rx.subarray(1);
        if (!ok) {
          if (gen === this._gen) this._authFailed = true;
          this._report('GameSimulation: server rejected the connection (bad token?)');
          this._failPings(gen, 'server rejected the token');
          s.destroy();
          return;
        }
        if (gen === this._gen) this._authed = true;
      }
      while (rx.length >= 2) {
        const pong = rx[0] === 0x40 && rx[1] === 0x05;
        rx = rx.subarray(2);
        if (pong && this._pings.length && this._pings[0].gen === gen) {
          const p = this._pings.shift();
          p.resolve(Date.now() - p.start);
        }
      }
    });
    s.on('error', (e) => {
      if (!this._closed && !this._authFailed) this._report(`GameSimulation: ${e.message}`);
    });
    s.on('close', () => {
      clearTimeout(timer);
      if (this._sock === s) {
        this._sock = null;
        this._authed = false;
      }
      this._failPings(gen, handshakeDone ? 'connection lost' : 'connection closed before handshake');
    });
    s.write(this._hello); // buffered by Node until connected; the answer is handled in 'data'
  }

  _failPings(gen, why) {
    const keep = [];
    for (const p of this._pings) {
      if (p.gen === gen) p.reject(new Error(`GameSimulation.sync: ${why}`));
      else keep.push(p);
    }
    this._pings = keep;
  }

  _report(msg) {
    this._lastErr = msg;
    if (this.onError) {
      try { this.onError(msg); } catch (_) { /* ignore errors in the callback */ }
    }
  }
}

module.exports = { GameSimulation, keyCode };
