// Run with node --test tests/pcm-worklet.test.mjs. No microphone required.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const source = readFileSync(new URL('../client/public/pcm-worklet.js', import.meta.url), 'utf8');

function recorder(sampleRate) {
  const messages = [];
  let worklet;
  vm.runInNewContext(source, {
    sampleRate,
    AudioWorkletProcessor: class { port = { postMessage: m => messages.push(m) }; },
    registerProcessor(name, Worklet) { worklet = new Worklet(); },
  });
  return {
    messages,
    push: samples => worklet.process([[samples]]),
    control: data => worklet.port.onmessage({ data }),
    finish() {
      this.control({ type: 'flush' });
      assert.equal(messages.pop().type, 'flushed');
      assert.equal(this.push([1]), false);
      assert.ok(messages.every(({ pcm }) => pcm.byteLength > 0 && pcm.byteLength <= 3200));
      return messages.flatMap(({ pcm }) => [...new Int16Array(pcm)]);
    },
  };
}

for (const rate of [8000, 16000, 22050, 44100, 48000, 88200, 96000, 192000]) {
  test(`timing, PCM and stop tail at ${rate} Hz are independent of callback size`, () => {
    const input = Float32Array.from({ length: rate + 337 }, (_, i) => 1.5 * Math.sin(i / 13));
    const expected = Array.from({ length: Math.floor(input.length * 16000 / rate) }, (_, i) => {
      const lo = Math.floor(i * rate / 16000);
      const hi = Math.floor((i + 1) * rate / 16000);
      let x = input[Math.ceil((i + 1) * rate / 16000) - 1];
      if (rate > 16000) x = input.subarray(lo, hi).reduce((a, b) => a + b, 0) / (hi - lo);
      return Math.trunc(Math.max(-1, Math.min(1, x)) * (x < 0 ? 32768 : 32767)) || 0;
    });
    for (const quantum of [127, 128, 1023, input.length]) {
      const r = recorder(rate);
      for (let i = 0; i < input.length; i += quantum) r.push(input.subarray(i, i + quantum));
      assert.deepEqual(r.finish(), expected);
    }
  });
}

test('mute cannot leak across an unfinished box and never drops time', () => {
  for (const rate of [16000, 44100, 48000]) {
    for (let split = 1; split < 50; ++split) {
      const r = recorder(rate);
      r.control({ type: 'mute', value: true });
      r.push(new Float32Array(split).fill(1));
      r.control({ type: 'mute', value: false });
      r.push(new Float32Array(137));
      const samples = r.finish();
      assert.equal(samples.length, Math.floor((137 + split) * 16000 / rate));
      assert.ok(samples.every(x => x === 0));
      assert.ok(r.messages[0].peak > 0);
    }
  }
});
