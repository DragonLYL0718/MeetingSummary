// The Dart client sends one request at a time. Inputs never leave this worker.
importScripts('ort.wasm.min.js');
ort.env.wasm.numThreads = 1;
ort.env.wasm.wasmPaths = new URL('./', self.location.href).href;

let session;
self.onmessage = async ({data}) => {
  try {
    if (typeof data === 'string') {
      const model = new URL('../' + data, self.location.href);
      session = await ort.InferenceSession.create(model.href, {executionProviders: ['wasm']});
      self.postMessage(true);
      return;
    }
    const features = filterbank(new DataView(data.buffer, data.byteOffset, data.byteLength));
    const input = new ort.Tensor('float32', features, [1, features.length / bins, bins]);
    const result = await session.run({[session.inputNames[0]]: input});
    const vector = result[session.outputNames[0]].data;
    self.postMessage(vector, [vector.buffer]);
  } catch (error) {
    self.postMessage(String(error));
  }
};

// Match sherpa-onnx 2.0.4 FeatureExtractorConfig and the model metadata:
// 16 kHz, 25 ms Povey windows every 10 ms, reflection padding, no dither,
// 80 log-power mel bins from 20 to 7600 Hz, then per-bin mean subtraction.
const bins = 80, frame = 400, hop = 160, fft = 512;
const windowValues = Float64Array.from({length: frame}, (_, i) =>
  (0.5 - 0.5 * Math.cos(2 * Math.PI * i / (frame - 1))) ** 0.85);
const mel = hz => 1127 * Math.log1p(hz / 700);
const step = (mel(7600) - mel(20)) / (bins + 1);
const filters = Array.from({length: bins}, (_, b) => {
  const weights = [];
  for (let k = 0; k < fft / 2; k++) {
    const position = (mel(16000 * k / fft) - mel(20)) / step;
    const weight = 1 - Math.abs(position - b - 1);
    if (weight > 0) weights.push([k, weight]);
  }
  return weights;
});

function filterbank(pcm) {
  const n = pcm.byteLength / 2;
  const frames = Math.floor((n + hop / 2) / hop);
  const output = new Float32Array(frames * bins);
  const means = new Float64Array(bins);
  const real = new Float64Array(fft), imag = new Float64Array(fft);
  for (let t = 0; t < frames; t++) {
    const start = t * hop + (hop - frame) / 2;
    let mean = 0;
    for (let i = 0; i < frame; i++) {
      const p = start + i;
      const index = p < 0 ? -p - 1 : p >= n ? 2 * n - p - 1 : p;
      real[i] = pcm.getInt16(2 * index, true) / 32768;
      mean += real[i];
    }
    mean /= frame;
    for (let i = frame - 1; i >= 0; i--) {
      const prev = real[i === 0 ? 0 : i - 1];
      real[i] = (real[i] - mean - 0.97 * (prev - mean)) * windowValues[i];
    }
    real.fill(0, frame);
    imag.fill(0);
    powerSpectrum(real, imag);
    for (let b = 0; b < bins; b++) {
      let sum = 0;
      for (const [k, weight] of filters[b]) sum += real[k] * weight;
      const value = Math.log(Math.max(2 ** -23, sum));
      output[t * bins + b] = value;
      means[b] += value;
    }
  }
  for (let i = 0; i < output.length; i++) output[i] -= means[i % bins] / frames;
  return output;
}

// Radix-2 FFT with precomputed roots and bit-reversed input indices.
const cos = Float64Array.from({length: fft / 2}, (_, i) => Math.cos(2 * Math.PI * i / fft));
const sin = Float64Array.from({length: fft / 2}, (_, i) => -Math.sin(2 * Math.PI * i / fft));
const reversed = Uint16Array.from({length: fft}, (_, i) => {
  let j = 0;
  for (let mask = 1; mask < fft; mask <<= 1) j = (j << 1) | ((i & mask) ? 1 : 0);
  return j;
});

function powerSpectrum(real, imag) {
  for (let i = 0; i < fft; i++) {
    const j = reversed[i];
    if (j > i) [real[i], real[j]] = [real[j], real[i]];
  }
  for (let size = 2; size <= fft; size *= 2) {
    const half = size / 2;
    for (let i = 0; i < fft; i += size) {
      for (let k = 0; k < half; k++) {
        const a = i + k, b = a + half, w = k * fft / size;
        const x = real[b] * cos[w] - imag[b] * sin[w];
        const y = real[b] * sin[w] + imag[b] * cos[w];
        real[b] = real[a] - x;
        imag[b] = imag[a] - y;
        real[a] += x;
        imag[a] += y;
      }
    }
  }
  for (let i = 0; i < fft / 2; i++) real[i] = real[i] ** 2 + imag[i] ** 2;
}
