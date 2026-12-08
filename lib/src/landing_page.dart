import 'dart:convert';

/// HTML page shown on the phone after scanning the QR code. It follows the
/// build over a WebSocket and offers the newest APK as soon as it is ready.
String renderLandingPage({required String projectName, required String token}) {
  return _template
      .replaceAll('{{PROJECT}}', const HtmlEscape().convert(projectName))
      .replaceAll('{{TOKEN}}', Uri.encodeQueryComponent(token));
}

const _template = r'''<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{{PROJECT}} · hub</title>
<style>
  :root { color-scheme: light dark; --accent: #0b6bcb; }
  body { margin: 0; font-family: system-ui, -apple-system, Segoe UI, Roboto, sans-serif;
         min-height: 100vh; display: grid; place-items: center; background: Canvas; color: CanvasText; }
  main { width: min(420px, 100% - 48px); text-align: center; }
  h1 { font-size: 1.5rem; margin: 0 0 4px; }
  .muted { opacity: .65; margin: 0 0 32px; }
  .status { font-size: 1rem; margin: 24px 0; min-height: 1.5em; }
  .error { white-space: pre-wrap; text-align: left; font: 12px ui-monospace, monospace;
           background: rgba(200,0,0,.08); padding: 12px; border-radius: 8px; display: none; }
  a.button { display: none; padding: 14px 24px; border-radius: 12px; background: var(--accent);
             color: #fff; text-decoration: none; font-weight: 600; }
  .hint { font-size: .85rem; opacity: .6; margin-top: 24px; }
  .dot { display: inline-block; width: 8px; height: 8px; border-radius: 50%; background: #999; margin-right: 8px; }
  .dot.live { background: #1a9c4a; }
</style>
</head>
<body>
<main>
  <h1>{{PROJECT}}</h1>
  <p class="muted"><span id="dot" class="dot"></span><span id="link">Connecting…</span></p>
  <p id="status" class="status">Waiting for the first build…</p>
  <a id="download" class="button" href="#">Install app</a>
  <pre id="error" class="error"></pre>
  <p class="hint">Keep this page open. When you save a file, hub rebuilds and the button updates.<br>
     Android will ask you to allow installs from your browser the first time.</p>
</main>
<script>
  const token = '{{TOKEN}}';
  const $ = (id) => document.getElementById(id);

  function render(state) {
    $('error').style.display = 'none';
    $('download').style.display = 'none';
    if (state.status === 'building') {
      $('status').textContent = 'Building…';
    } else if (state.status === 'ready') {
      $('status').textContent = 'Build #' + state.build + ' is ready';
      $('download').href = state.url;
      $('download').style.display = 'inline-block';
    } else if (state.status === 'failed') {
      $('status').textContent = 'Build failed';
      $('error').textContent = state.message || '';
      $('error').style.display = 'block';
    }
  }

  function connect() {
    const socket = new WebSocket('ws://' + location.host + '/ws?t=' + token);
    socket.onopen = () => { $('dot').classList.add('live'); $('link').textContent = 'Connected to your computer'; };
    socket.onmessage = (event) => render(JSON.parse(event.data));
    socket.onclose = () => {
      $('dot').classList.remove('live');
      $('link').textContent = 'Disconnected, retrying…';
      setTimeout(connect, 2000);
    };
  }
  connect();
</script>
</body>
</html>
''';
