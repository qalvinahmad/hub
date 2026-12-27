/// The page `hub mirror` serves on this computer. Video is decoded by the
/// browser (WebCodecs); touches and keys go back over the same socket.
///
/// With `&phone=<id>` it shows only that phone and fills the window. Hub for
/// macOS uses this for its mirror windows and gets the video size as a message.
/// `&private=<id>` does the same with a private screen, which does not show on
/// the phone.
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
  body.single nav button, body.single nav select { height: 32px; border: 0; background: none; padding: 0 8px; }
  body.single nav button:hover, body.single nav select:hover { background: var(--raised); }
  select { height: 36px; padding: 0 8px; border: 1px solid var(--line); border-radius: 8px; background: var(--raised);
           color: var(--text); font: inherit; }
  select:focus-visible { outline: 2px solid var(--periwinkle); outline-offset: 2px; }
  section { position: relative; }
  section.drop::after { content: 'Drop to install an APK or copy files'; position: absolute; inset: 0; display: grid;
           place-items: center; padding: 24px; text-align: center; background: rgb(22 26 35 / .85);
           border: 2px dashed var(--periwinkle); border-radius: 12px; pointer-events: none; }
  .status { position: absolute; bottom: 60px; margin: 0; max-width: calc(100% - 24px); padding: 8px 12px;
           border-radius: 8px; background: var(--raised); border: 1px solid var(--line); overflow-wrap: anywhere; }
  .status.error { color: var(--red); }
  .apps { position: absolute; inset: 0 0 44px; display: flex; flex-direction: column; gap: 8px; padding: 12px;
          background: var(--ink); }
  .apps input { height: 36px; padding: 0 12px; border: 1px solid var(--line); border-radius: 8px;
          background: var(--raised); color: var(--text); font: inherit; }
  .apps input:focus-visible { outline: 2px solid var(--periwinkle); }
  .apps div { flex: 1; min-height: 0; overflow-y: auto; }
  .apps button { display: block; width: 100%; border: 0; background: none; text-align: left; overflow: hidden;
          text-overflow: ellipsis; white-space: nowrap; }
  .apps button:hover { background: var(--raised); }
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
const isPrivate = query.has('private');
const only = query.get('private') || query.get('phone');
document.body.classList.toggle('single', !!only);
const $ = (id) => document.getElementById(id);
const address = (path, extra) => path + '?' + new URLSearchParams({ t: token, ...extra });
const socketUrl = (path, extra) => 'ws://' + location.host + address(path, extra);
const phones = new Map();

const KEYS = { Backspace: 67, Delete: 112, Enter: 66, Tab: 61, Escape: 111, ArrowUp: 19, ArrowDown: 20,
               ArrowLeft: 21, ArrowRight: 22, Home: 122, End: 123, PageUp: 92, PageDown: 93 };

function element(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text) node.textContent = text;
  return node;
}

async function ask(path, extra, options) {
  let response;
  try {
    response = await fetch(address(path, extra), options);
  } catch {
    throw new Error('hub is not running.');
  }
  const body = await response.json().catch(() => ({}));
  if (!response.ok) throw new Error(body.error || 'hub could not do that.');
  return body;
}

const RATES = [15, 30, 45, 60, 90, 120];
let maxFps = 120;

// Picks the frame rate of one phone. scrcpy fixes it when the video starts, so
// every change restarts the video: go down soon, go up slowly, and never return
// to a rate that was too much.
class FrameRate {
  constructor() {
    this.auto = 30;
    this.ceiling = 60;
    this.reset();
  }

  get choice() { return Number(localStorage.getItem('fps')) || 0; }
  get value() { return Math.min(this.choice || this.auto, maxFps); }

  reset() { this.frames = this.delay = this.bad = this.good = 0; this.fastest = Infinity; }

  // `sent` and `now` are in milliseconds, on clocks with different zeros.
  frame(sent, now) {
    const travel = now - sent;
    this.fastest = Math.min(this.fastest, travel);
    this.delay = Math.max(this.delay, travel - this.fastest);
    this.frames++;
  }

  // Called once a second. Returns true when the video should restart.
  tick(queue) {
    const { frames, delay } = this;
    this.frames = this.delay = 0;
    if (this.choice || !frames) return false;
    const late = delay > 400 || queue > this.auto / 5;
    // The phone only sends frames while something moves.
    const busy = frames >= this.auto * 0.8;
    this.bad = late ? this.bad + 1 : 0;
    this.good = late ? 0 : this.good + (busy && delay < 150 ? 1 : 0);
    const steps = RATES.filter((rate) => rate <= Math.min(this.ceiling, maxFps));
    const next = this.bad >= 3 ? steps.filter((rate) => rate < this.auto).pop()
      : this.good >= 8 ? steps.find((rate) => rate > this.auto) : null;
    if (!next) return false;
    if (next < this.auto) this.ceiling = next;
    this.auto = next;
    return true;
  }

  // The video broke off. Stay gentle in case the phone could not cope.
  broke() {
    if (!this.choice && this.auto > 30) this.auto = this.ceiling = 30;
  }
}
const rates = new Map(); // Outlives the view, so a phone that returns keeps its rate.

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
    const addButton = (label, action) => {
      const button = element('button', '', label);
      button.type = 'button';
      button.onclick = action;
      nav.append(button);
    };
    // Home and Recents would act on the phone itself.
    const keys = isPrivate ? [['Back', 4]] : [['Back', 4], ['Home', 3], ['Recents', 187]];
    for (const [label, key] of keys) addButton(label, () => this.send({ type: 'key', code: key }));
    if (isPrivate) addButton('Apps', () => this.toggleApps());
    else if (!only && info.private) {
      addButton('Private', () => window.open(address('/', { private: info.id }), '_blank'));
    }
    if (!rates.has(info.id)) rates.set(info.id, new FrameRate());
    this.rate = rates.get(info.id);
    this.fps = element('select');
    this.fps.setAttribute('aria-label', 'Frame rate');
    this.fps.title = 'Frame rate';
    for (const rate of [0, ...RATES.filter((r) => r <= maxFps)]) {
      const option = element('option', '', rate ? rate + ' fps' : 'Auto');
      option.value = rate;
      this.fps.append(option);
    }
    this.fps.value = this.rate.choice;
    this.fps.onchange = () => {
      localStorage.setItem('fps', this.fps.value);
      for (const view of phones.values()) view.restart?.();
    };
    nav.append(this.fps);
    this.status = element('p', 'status');
    this.status.setAttribute('role', 'status');
    this.status.hidden = true;
    this.root.append(title, screen, nav, this.status);
    this.context = this.canvas.getContext('2d');
    this.info = info;
    this.listen();
    this.acceptFiles();
    this.connect();
    this.timer = setInterval(() => {
      // Background pages run late, which says nothing about the computer.
      if (document.hidden) { this.rate.reset(); return; }
      this.showRate();
      // Restarting a private screen closes its apps, so its rate stays.
      if (isPrivate) return;
      if (this.rate.tick(this.decoder ? this.decoder.decodeQueueSize : 0)) this.restart();
    }, 1000);
    if (isPrivate) this.toggleApps();
  }

  showRate() {
    this.fps.options[0].textContent = this.rate.choice ? 'Auto' : 'Auto ' + this.rate.value;
  }

  restart() {
    this.restarting = true;
    this.showRate();
    this.fps.value = this.rate.choice;
    this.send({ type: 'restart' });
  }

  say(text, error) {
    clearTimeout(this.quiet);
    this.status.textContent = text;
    this.status.className = error ? 'status error' : 'status';
    this.status.hidden = false;
    if (error !== undefined) this.quiet = setTimeout(() => { this.status.hidden = true; }, error ? 12000 : 5000);
  }

  acceptFiles() {
    const hasFiles = (event) => event.dataTransfer.types.includes('Files');
    let depth = 0;
    const mark = (change) => (event) => {
      if (!hasFiles(event)) return;
      event.preventDefault();
      depth += change;
      this.root.classList.toggle('drop', depth > 0);
    };
    this.root.ondragenter = mark(1);
    this.root.ondragleave = mark(-1);
    this.root.ondragover = (event) => {
      if (!hasFiles(event)) return;
      event.preventDefault();
      event.dataTransfer.dropEffect = 'copy';
    };
    this.root.ondrop = (event) => {
      if (!hasFiles(event)) return;
      event.preventDefault();
      depth = 0;
      this.root.classList.remove('drop');
      const files = [];
      let folders = false;
      for (const item of event.dataTransfer.items) {
        if (item.kind !== 'file') continue;
        if (item.webkitGetAsEntry?.()?.isDirectory) folders = true;
        else files.push(item.getAsFile());
      }
      this.sending = (this.sending || Promise.resolve()).then(() => this.sendFiles(files, folders));
    };
  }

  async sendFiles(files, folders) {
    const failed = folders ? ['Folders cannot be copied. Drop the files inside.'] : [];
    let last = '';
    for (const [i, file] of files.entries()) {
      const count = files.length > 1 ? ' (' + (i + 1) + ' of ' + files.length + ')' : '';
      this.say((/\.apk$/i.test(file.name) ? 'Installing ' : 'Copying ') + file.name + count);
      try {
        last = (await ask('/files/' + encodeURIComponent(this.info.id), { name: file.name },
                          { method: 'POST', body: file })).message;
      } catch (error) {
        failed.push(file.name + ': ' + error.message);
      }
    }
    if (failed.length) this.say(failed.join(' '), true);
    else if (files.length) this.say(files.length > 1 ? files.length + ' files done' : last, false);
    if (this.apps) { this.toggleApps(); this.toggleApps(); }
  }

  // The list of apps for the private screen, which has no launcher.
  async toggleApps() {
    if (this.apps) {
      this.apps.remove();
      this.apps = null;
      this.canvas.focus();
      return;
    }
    const box = this.apps = element('div', 'apps');
    const search = element('input');
    search.type = 'search';
    search.placeholder = 'Search apps';
    search.setAttribute('aria-label', 'Search apps');
    const list = element('div', '', 'Loading apps');
    box.append(search, list);
    this.root.append(box);
    search.focus();
    try {
      const apps = await ask('/apps/' + encodeURIComponent(this.info.id));
      const show = () => {
        const wanted = search.value.trim().toLowerCase();
        const found = apps.filter((app) => (app.name + ' ' + app.package).toLowerCase().includes(wanted));
        list.replaceChildren(...found.map((app) => {
          const button = element('button', '', app.name);
          button.type = 'button';
          button.title = app.package;
          button.onclick = () => { this.open(app.package); this.toggleApps(); };
          return button;
        }));
        if (!found.length) list.textContent = 'No app matches.';
      };
      search.oninput = show;
      search.onkeydown = (event) => { if (event.key === 'Enter') list.querySelector('button')?.click(); };
      show();
    } catch (error) {
      list.textContent = error.message;
    }
  }

  open(name) {
    this.app = name;
    this.send({ type: 'open', package: name });
  }

  // A PNG of the screen for the agent, empty before the first frame.
  snapshot() {
    const png = this.canvas.hidden ? '' : this.canvas.toDataURL('image/png').split(',')[1];
    this.send({ type: 'snapshot', png });
  }

  connect() {
    if (!('VideoDecoder' in window)) {
      this.fail('This browser cannot decode the video. Use a recent Chrome, Edge, Safari or Firefox.');
      return;
    }
    const socket = this.socket = new WebSocket(
      socketUrl('/screen/' + encodeURIComponent(this.info.id), { fps: this.rate.value, private: isPrivate ? 1 : 0 }));
    this.rate.reset();
    this.live = false;
    socket.binaryType = 'arraybuffer';
    socket.onmessage = (event) => {
      if (typeof event.data !== 'string') { this.packet(event.data); return; }
      const message = JSON.parse(event.data);
      if (message.type === 'snapshot') this.snapshot();
      // A restart ends the app on a private screen, so open it again.
      else if (message.type === 'ready') { if (isPrivate && this.app) this.open(this.app); }
      else this.fail(message.error);
    };
    socket.onclose = () => {
      this.closeDecoder();
      if (this.live && !this.restarting) this.rate.broke();
      if (!this.removed) this.retry = setTimeout(() => this.connect(), this.restarting ? 100 : 2000);
      this.restarting = false;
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
      this.live = true;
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
    this.rate.frame(time / 1000, performance.now());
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
    clearInterval(this.timer);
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
  maxFps = state.maxFps;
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

// A file dropped beside a phone must not replace the page.
for (const type of ['dragover', 'drop']) addEventListener(type, (event) => event.preventDefault());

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
