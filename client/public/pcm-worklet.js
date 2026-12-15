// Capture worklet: context-rate Float32 in, 16 kHz PCM16 out.
//
// Plan section 8 warns that Safari and some Bluetooth mics silently ignore
// `new AudioContext({sampleRate: 16000})`, so this never assumes it got the
// rate it asked for -- it resamples from whatever `sampleRate` actually is.
//
// Downsampling is a box average over each output sample's input span, not
// nearest-neighbour picking. Decimating without averaging aliases anything
// above 8 kHz back down into the speech band, which is exactly where the
// consonant detail Whisper needs lives.

const TARGET_RATE = 16000;
const FRAMES_PER_MESSAGE = 1600; // 100 ms at 16 kHz

class PCMWorklet extends AudioWorkletProcessor {
  constructor() {
    super();
    this.phase = this.sum = this.count = 0;
    this.out = new Int16Array(FRAMES_PER_MESSAGE);
    this.outLen = this.peak = 0;
    this.muted = this.stopped = this.mutedBox = false;
    this.port.onmessage = ({ data }) => {
      if (data?.type === 'mute') {
        this.muted = !!data.value;
      } else if (data?.type === 'flush') {
        this.stopped = true;
        if (this.outLen) this.send();
        this.port.postMessage({ type: 'flushed' });
      }
    };
  }

  send() {
    const pcm = this.out.slice(0, this.outLen).buffer;
    this.port.postMessage({ pcm, peak: this.peak }, [pcm]);
    this.outLen = this.peak = 0;
  }

  emit(value) {
    this.peak = Math.max(this.peak, Math.abs(value));
    // Keep metering during mute, but silence even a partially muted box.
    const sample = this.muted || this.mutedBox ? 0 : Math.max(-1, Math.min(1, value));
    this.mutedBox = false;
    this.out[this.outLen++] = sample < 0 ? sample * 0x8000 : sample * 0x7fff;
    if (this.outLen === FRAMES_PER_MESSAGE) this.send();
  }

  process(inputs) {
    if (this.stopped) return false;
    const channel = inputs[0]?.[0];
    if (!channel) return true;

    // Integer phase keeps the output length independent of callback sizes.
    // Box k ends at floor(k * sampleRate / TARGET_RATE). If a boundary
    // falls inside this sample, the sample belongs to the next box.
    for (let i = 0; i < channel.length; ++i) {
      const x = channel[i];
      this.phase += TARGET_RATE;
      if (sampleRate <= TARGET_RATE) {
        while (this.phase >= sampleRate) {
          this.emit(x);
          this.phase -= sampleRate;
        }
      } else {
        if (this.phase > sampleRate) {
          this.emit(this.sum / this.count);
          this.phase -= sampleRate;
          this.sum = this.count = 0;
        }
        this.mutedBox ||= this.muted;
        this.sum += x;
        this.count++;
        if (this.phase === sampleRate) {
          this.emit(this.sum / this.count);
          this.phase = this.sum = this.count = 0;
        }
      }
    }
    return true;
  }
}

registerProcessor('pcm-worklet', PCMWorklet);
