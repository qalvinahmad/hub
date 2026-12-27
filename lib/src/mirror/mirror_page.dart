/// The page `hub mirror` serves on this computer. Video is decoded by the
/// browser (WebCodecs); touches and keys go back over the same socket.
///
/// With `&phone=<id>` it shows only that phone and fills the window. Hub for
/// macOS uses this for its mirror windows and gets the video size as a message.
const mirrorPage = r'''<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>hub mirror</title>
<style>
  :root { --ink: #161a23; --raised: #1c2130; --line: #2c3242; --text: #e8ecf6; --dim: #a9b1c4;
          --blue: #2142e8; --periwinkle: #93a8ff; --amber: #f5b935; --red: #ff8b8b; color-scheme: dark; }
  * { box-sizing: border-box; }
  body { margin: 0; height: 100vh; display: flex; flex-direction: column; background: var(--ink); color: var(--text);
         font: 14px/1.4 system-ui, -apple-system, "Segoe UI", Roboto, sans-serif; }
  header { display: flex; align-items: center; gap: 16px; padding: 12px 24px; min-height: 60px;
           border-bottom: 1px solid var(--line); }
  header strong { font-size: 16px; }
  #agent { flex: 1; color: var(--dim); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  #agent.active { color: var(--amber); }
  button { height: 36px; padding: 0 16px; border: 1px solid var(--line); border-radius: 8px; background: var(--raised);
           color: var(--text); font: inherit; cursor: pointer; }
  button:hover { border-color: var(--dim); }
  button:focus-visible, canvas:focus-visible { outline: 2px solid var(--periwinkle); outline-offset: 2px; }
  #stop { background: var(--blue); border-color: var(--blue); }
  main { flex: 1; min-height: 0; display: flex; justify-content: safe center; gap: 32px; padding: 24px; overflow-x: auto; }
  section { display: flex; flex-direction: column; align-items: center; gap: 12px; min-width: 240px; }
  h2 { margin: 0; font-size: 14px; font-weight: 600; }
  h2 span { color: var(--dim); font-weight: 400; }
  .screen { flex: 1; min-height: 0; display: grid; place-items: center; }
  canvas { display: block; max-width: 100%; max-height: calc(100vh - 212px); border-radius: 12px; background: #000;
           touch-action: none; }
  section.agent canvas { box-shadow: 0 0 0 2px var(--amber); }
  .note { max-width: 36ch; text-align: center; color: var(--dim); }
  .note.error { color: var(--red); }
  nav { display: flex; gap: 8px; }
  [hidden] { display: none !important; }
  /* One phone in a window of its own. The Mac app counts on the 44px bar. */
  body.single header, body.single h2 { display: none; }
  body.single main { padding: 0; overflow: hidden; }
  body.single section { flex: 1; min-width: 0; gap: 0; }
  body.single .screen { width: 100%; }
  body.single canvas { max-height: calc(100vh - 44px); border-radius: 0; outline: none; }
  body.single section.agent canvas { box-shadow: inset 0 0 0 2px var(--amber); }
  body.single section.agent nav { background: #4a3a10; }
  body.single nav { width: 100%; height: 44px; justify-content: space-evenly; align-items: center; }
  body.single nav button { height: 32px; border: 0; background: none; }
  body.single nav button:hover { background: var(--raised); }
</style>
</head>
<body>
<header>
  <strong>hub mirror</strong>
  <span id="agent" role="status"></span>
  <button id="stop" type="button" hidden>Stop agents</button>
</header>
<main id="phones"></main>
<script>
const query = new URLSearchParams(location.search);
const token = query.get('t');
const only = query.get('phone');
document.body.classList.toggle('single', !!only);
const $ = (id) => document.getElementById(id);
const socketUrl = (path) => 'ws://' + location.host + path + '?t=' + encodeURIComponent(token);
const phones = new Map();

const KEYS = { Backspace: 67, Delete: 112, Enter: 66, Tab: 61, Escape: 111, ArrowUp: 19, ArrowDown: 20,
               ArrowLeft: 21, ArrowRight: 22, Home: 122, End: 123, PageUp: 92, PageDown: 93 };

function element(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text) node.textContent = text;
  return node;
}

class PhoneView {
  constructor(info) {
    this.root = element('section');
    this.root.setAttribute('aria-label', info.name);
    const title = element('h2', '', info.name + ' ');
    title.append(element('span', '', 'Android ' + info.android + ', ' + info.connection));
    this.canvas = element('canvas');
    this.canvas.tabIndex = 0;
    this.canvas.setAttribute('aria-label', 'Screen of ' + info.name);
    this.canvas.hidden = true;
    this.note = element('p', 'note', 'Connecting');
    const screen = element('div', 'screen');
    screen.append(this.canvas, this.note);
    const nav = element('nav');
    for (const [label, key] of [['Back', 4], ['Home', 3], ['Recents', 187]]) {
      const button = element('button', '', label);
      button.type = 'button';
      button.onclick = () => this.send({ type: 'key', code: key });
      nav.append(button);
    }
    this.root.append(title, screen, nav);
    this.context = this.canvas.getContext('2d');
    this.info = info;
    this.listen();
    this.connect();
  }

  connect() {
    if (!('VideoDecoder' in window)) {
      this.fail('This browser cannot decode the video. Use a recent Chrome, Edge, Safari or Firefox.');
      return;
    }
    const socket = this.socket = new WebSocket(socketUrl('/screen/' + encodeURIComponent(this.info.id)));
    socket.binaryType = 'arraybuffer';
    socket.onmessage = (event) => {
      if (typeof event.data === 'string') this.fail(JSON.parse(event.data).error);
      else this.packet(event.data);
    };
    socket.onclose = () => {
      this.closeDecoder();
      if (!this.removed) this.retry = setTimeout(() => this.connect(), 2000);
    };
  }

  fail(message) {
    this.canvas.hidden = true;
    this.note.hidden = false;
    this.note.className = 'note error';
    this.note.textContent = message;
  }

  packet(buffer) {
    const view = new DataView(buffer);
    const flags = view.getUint8(0);
    if (flags & 0x80) {
      this.canvas.width = view.getUint32(4);
      this.canvas.height = view.getUint32(8);
      if (only) window.webkit?.messageHandlers?.hub?.postMessage({ width: this.canvas.width, height: this.canvas.height });
      this.config = null;
      return;
    }
    const data = new Uint8Array(buffer, 12);
    if (flags & 0x40) {
      this.config = data;
      this.closeDecoder();
      this.decoder = new VideoDecoder({
        output: (frame) => {
          this.context.drawImage(frame, 0, 0, this.canvas.width, this.canvas.height);
          frame.close();
          this.note.hidden = true;
          if (this.canvas.hidden) {
            this.canvas.hidden = false;
            if (only) this.canvas.focus();
          }
        },
        error: () => { this.closeDecoder(); this.socket.close(); },
      });
      this.decoder.configure({ codec: codecName(data), optimizeForLatency: true });
      return;
    }
    if (!this.decoder || this.decoder.state !== 'configured') return;
    const key = (flags & 0x20) !== 0;
    if (key) this.started = true;
    if (!this.started) return;
    let chunk = data;
    if (key && this.config) {
      chunk = new Uint8Array(this.config.length + data.length);
      chunk.set(this.config);
      chunk.set(data, this.config.length);
    }
    const time = Number(view.getBigUint64(0) & 0x1fffffffffffffffn);
    this.decoder.decode(new EncodedVideoChunk({ type: key ? 'key' : 'delta', timestamp: time, data: chunk }));
  }

  closeDecoder() {
    if (this.decoder && this.decoder.state !== 'closed') this.decoder.close();
    this.decoder = null;
    this.started = false;
  }

  send(message) {
    if (this.socket && this.socket.readyState === WebSocket.OPEN) this.socket.send(JSON.stringify(message));
  }

  point(event) {
    const box = this.canvas.getBoundingClientRect();
    const { width, height } = this.canvas;
    const clamp = (value, max) => Math.max(0, Math.min(max - 1, Math.round(value)));
    return { x: clamp((event.clientX - box.left) * width / box.width, width),
             y: clamp((event.clientY - box.top) * height / box.height, height), width, height };
  }

  listen() {
    const canvas = this.canvas;
    const touch = (action) => (event) => this.send({ type: 'touch', action, ...this.point(event) });
    canvas.onpointerdown = (event) => {
      if (event.button !== 0 || !event.isPrimary) return;
      canvas.setPointerCapture(event.pointerId);
      this.pressed = true;
      touch(0)(event);
    };
    canvas.onpointermove = (event) => { if (this.pressed && event.isPrimary) touch(2)(event); };
    canvas.onpointerup = canvas.onpointercancel = (event) => {
      if (!this.pressed || !event.isPrimary) return;
      this.pressed = false;
      touch(1)(event);
    };
    canvas.oncontextmenu = (event) => event.preventDefault();
    canvas.addEventListener('wheel', (event) => {
      event.preventDefault();
      const unit = event.deltaMode === 1 ? 3 : 100;
      this.send({ type: 'scroll', dx: -event.deltaX / unit, dy: -event.deltaY / unit, ...this.point(event) });
    }, { passive: false });
    canvas.onkeydown = (event) => {
      if (event.isComposing || event.ctrlKey || event.metaKey) return;
      if (event.key in KEYS) {
        event.preventDefault();
        this.send({ type: 'key', code: KEYS[event.key], shift: event.shiftKey });
      } else if ([...event.key].length === 1) {
        event.preventDefault();
        this.send({ type: 'text', text: event.key });
      }
    };
    canvas.onpaste = (event) => {
      const text = event.clipboardData.getData('text');
      if (text) this.send({ type: 'text', text });
    };
  }

  remove() {
    this.removed = true;
    clearTimeout(this.retry);
    if (this.socket) this.socket.close();
    this.closeDecoder();
    this.root.remove();
  }
}

// "avc1" plus profile, constraints and level from the SPS.
function codecName(config) {
  for (let i = 0; i + 6 < config.length; i++) {
    if (config[i] === 0 && config[i + 1] === 0 && config[i + 2] === 1 && (config[i + 3] & 0x1f) === 7) {
      return 'avc1.' + [4, 5, 6].map((n) => config[i + n].toString(16).padStart(2, '0')).join('');
    }
  }
  return 'avc1.42e01e';
}

function render(state) {
  const seen = new Set();
  for (const info of state.phones) {
    if (only && info.id !== only) continue;
    seen.add(info.id);
    const known = phones.get(info.id);
    if (known && known.info.approved === info.approved) continue;
    if (known) { known.remove(); phones.delete(info.id); }
    let view;
    if (info.approved) {
      view = new PhoneView(info);
    } else {
      const root = element('section');
      root.append(element('h2', '', info.name),
                  element('p', 'note', 'Not approved. Run `hub allow` in a terminal.'));
      view = { root, info, remove: () => root.remove() };
    }
    phones.set(info.id, view);
    $('phones').append(view.root);
  }
  for (const [id, view] of phones) if (!seen.has(id)) { view.remove(); phones.delete(id); }
  $('empty')?.remove();
  if (!phones.size) {
    const empty = element('p', 'note', 'No phone connected. Run `hub pair`, or plug one in with USB debugging on.');
    empty.id = 'empty';
    $('phones').append(empty);
  }

  const active = !state.stopped && state.agent;
  for (const view of phones.values()) view.root.classList.toggle('agent', !!active && active.device === view.info.id);
  const name = active && phones.get(active.device)?.info.name;
  $('agent').className = active ? 'active' : '';
  $('agent').textContent = state.stopped ? 'Agents are stopped'
    : active ? 'Agent on ' + (name || 'a phone') + ': ' + active.action : '';
  $('stop').hidden = false;
  $('stop').textContent = state.stopped ? 'Allow agents' : 'Stop agents';
  $('stop').onclick = () => control.send(JSON.stringify({ type: state.stopped ? 'resume' : 'stop' }));
}

let control;
function connect() {
  control = new WebSocket(socketUrl('/state'));
  control.onmessage = (event) => render(JSON.parse(event.data));
  control.onclose = () => {
    $('agent').className = '';
    $('agent').textContent = 'hub is not running';
    $('stop').hidden = true;
    setTimeout(connect, 2000);
  };
}
connect();
</script>
</body>
</html>
''';
