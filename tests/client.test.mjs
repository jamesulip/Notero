// Exercise the actual client module without a microphone, browser or network.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { runInNewContext } from 'node:vm';
import { setImmediate as tick } from 'node:timers/promises';

const html = readFileSync(new URL('../client/index.html', import.meta.url), 'utf8');
const source = html.split('<script type="module">')[1].split('</script>')[0];

function client({ oldWorklet = false, badModule = false } = {}) {
  const elements = {}, sockets = [], timers = new Map();
  const element = () => ({
    firstElementChild: { style: {} }, selectedOptions: [], children: [],
    appendChild(child) { this.children.push(child); },
  });
  const get = id => elements[id] ??= element();
  const track = { stop() { this.stopped = true; } };
  let port;
  class WebSocket {
    static OPEN = 1;
    readyState = 1;
    sent = [];
    constructor() {
      sockets.push(this);
      queueMicrotask(() => this.onopen());
    }
    send(data) { this.sent.push(typeof data === 'string' ? JSON.parse(data) : data); }
    receive(m) { this.onmessage?.({ data: JSON.stringify(m) }); }
    status(state) { this.receive({ type: 'status', state }); }
    close() { this.readyState = 3; this.onclose?.(); }
  }
  class AudioContext {
    audioWorklet = { addModule() { if (badModule) throw new Error('module missing'); } };
    resume() {}
    createMediaStreamSource() { return { connect() {} }; }
    createGain() {}
    close() { this.state = 'closed'; }
  }
  class AudioWorkletNode {
    constructor() {
      port = this.port = {
        addEventListener(_, listener) { this.listener = listener; },
        postMessage({ type }) {
          if (type !== 'flush' || oldWorklet) return;
          this.onmessage({ data: { pcm: new ArrayBuffer(160), peak: 0 } });
          this.listener({ data: { type: 'flushed' } });
        },
      };
    }
    connect() { return this; }
    disconnect() {}
  }
  runInNewContext(source, {
    WebSocket, AudioContext, AudioWorkletNode, crypto,
    navigator: { mediaDevices: { getUserMedia: () => ({ getTracks: () => [track] }) } },
    document: { getElementById: get, createElement: element, body: {} },
    location: {}, window: { scrollTo() {} }, fetch: async () => { throw Error(); },
    setTimeout(fn, ms) { timers.set(fn, ms); return fn; },
    clearTimeout(fn) { timers.delete(fn); },
  });
  return {
    get, track, sockets, timers, click: get('go').onclick,
    fire(ms) {
      const fn = [...timers.keys()].find(fn => timers.get(fn) === ms);
      assert.ok(fn, `expected timer at ${ms} ms`);
      timers.delete(fn);
      return fn();
    },
    audio(pcm) { port.onmessage({ data: { pcm, peak: 0 } }); },
    async start() {
      const started = this.click();
      await tick();
      const socket = sockets.at(-1);
      socket.status('listening');
      await started;
      return socket;
    },
  };
}

test('start failures release the microphone and unlock controls', async () => {
  for (const failure of ['module', 'timeout', 'session_exists', 'at_capacity']) {
    const ui = client({ badModule: failure === 'module' });
    const started = ui.click();
    await tick();
    if (failure === 'timeout') ui.fire(10000);
    else ui.sockets[0]?.receive({ type: 'error', code: failure, message: failure });
    await started;
    assert.equal(ui.track.stopped, true);
    assert.equal(ui.get('go').disabled, false);
    assert.ok(ui.get('s-msg').textContent);
    assert.equal(ui.timers.size, 0);
  }
});

test('stop drains worklet and final events, even with an older worklet', async () => {
  for (const oldWorklet of [false, true]) {
    const ui = client({ oldWorklet });
    const ws = await ui.start();
    const stopped = ui.click();
    if (oldWorklet) ui.fire(500);
    await tick();
    if (!oldWorklet) assert.equal(ws.sent.at(-2).byteLength, 160);
    assert.equal(ws.sent.at(-1).type, 'stop');
    assert.equal(ui.get('go').disabled, true);
    for (const id of [1, 1, 2]) ws.receive({ type: 'final', segment: { id, text: 'word', end_ms: 9 } });
    ws.status('idle');
    await stopped;
    assert.equal(ui.get('finals').children.length, 2);
    assert.equal(ws.readyState, 3);
    assert.equal(ui.timers.size, 0);
    assert.equal((await ui.start()).readyState, 1);
  }
});

test('buffer survives refused reconnects, warns on overflow and drains only after admission', async () => {
  const ui = client();
  (await ui.start()).close();
  const frames = Array.from({ length: 32 }, () => new ArrayBuffer(32000));
  frames.forEach(ui.audio);
  const first = ui.fire(500);
  await tick();
  ui.sockets[1].receive({ type: 'error', code: 'session_busy' });
  await first;
  assert.equal(ui.sockets[1].sent.length, 1);
  const next = ui.fire(1000);
  await tick();
  const ws = ui.sockets[2];
  assert.equal(ws.sent.length, 1);
  ws.status('listening');
  await next;
  assert.equal(ws.sent.length, 31);
  frames.slice(2).forEach((frame, i) => assert.equal(ws.sent[i + 1], frame));
  assert.match(ui.get('audio-loss').textContent, /2\.0s/);
});

test('permanent resume failure stops capture and discloses unsent audio', async () => {
  const ui = client();
  (await ui.start()).close();
  ui.audio(new ArrayBuffer(32000));
  const attempted = ui.fire(500);
  await tick();
  ui.sockets[1].receive({ type: 'error', code: 'session_exists' });
  await attempted;
  assert.equal(ui.track.stopped, true);
  assert.equal(ui.timers.size, 0);
  assert.match(ui.get('audio-loss').textContent, /lost/);
  assert.match(ui.get('s-msg').textContent, /session_exists/);
});

test('stop during reconnect sends all queued frames before stop and cancels retry timers', async () => {
  const ui = client();
  (await ui.start()).close();
  ui.audio(new ArrayBuffer(3200));
  const attempt = ui.fire(500);
  const stopping = ui.click();
  await tick();
  const ws = ui.sockets.at(-1);
  assert.equal(ws.sent.length, 1);
  ws.status('listening');
  await attempt;
  await tick();
  assert.deepEqual(ws.sent.map(d => d.type ?? d.byteLength), ['start', 3200, 160, 'stop']);
  ws.close();
  await stopping;
  assert.match(ui.get('s-msg').textContent, /did not confirm/);
  assert.equal(ui.timers.size, 0);
  assert.equal(ui.get('go').disabled, false);
});
