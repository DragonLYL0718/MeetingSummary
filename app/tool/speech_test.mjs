// Run with Node 22+. Optionally pass a local, unmodified catalog ZIP using
// VOSK_TEST_MODEL to run a silent streaming smoke test without any network.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { Worker } from 'node:worker_threads';
import { runInNewContext } from 'node:vm';

const folder = new URL('../assets/local/speech/', import.meta.url);
const read = name => readFileSync(new URL(name, folder));
const catalog = JSON.parse(read('catalog.json'));
const assets = Object.fromEntries(catalog.assets.map(name => [name, read(name)]));

// Run the same embedded browser worker on Node, without a browser or DOM.
class LocalWorker {
  constructor(script) {
    const shim = `
      const {parentPort} = require('node:worker_threads');
      globalThis.self = globalThis;
      globalThis.location = { href: 'blob:test' };
      globalThis.postMessage = value => parentPort.postMessage(value);
      globalThis.fetch = () => { throw new Error('Unexpected network request'); };
      parentPort.on('message', data => self.onmessage({ data }));
      (function(module, exports) {
    `;
    this.thread = new Worker(shim + script + '\n})();', { eval: true });
    this.thread.on('message', data => this.onmessage({ data }));
    this.thread.on('error', e => this.onerror(e));
  }

  postMessage(...args) { this.thread.postMessage(...args); }
  terminate() { this.thread.terminate(); }
}

const context = {
  Worker: LocalWorker, setTimeout, clearTimeout,
  Blob: class { constructor(parts) { this.script = parts.map(p => Buffer.from(p).toString()).join(''); } },
  URL: { createObjectURL: blob => blob.script, revokeObjectURL() {} },
};
runInNewContext(read('engine.js').toString(), context);
const open = context.localSpeech.open;

test('Vosk packs have distinct language keys and pinned ZIPs', () => {
  assert.equal(catalog.packs.length, 29);
  assert.equal(new Set(catalog.packs.map(p => p.source)).size, catalog.packs.length);
  for (const pack of catalog.packs) {
    assert.equal(pack.id, 'vosk-' + pack.source);
    assert.ok(pack.version && pack.name && pack.sourceName);
    assert.ok(['Apache-2.0', 'MIT'].includes(pack.license));
    assert.equal(pack.files.length, 1);
    const [file] = pack.files;
    assert.equal(file.name, 'model.zip');
    assert.match(file.url, /^https:\/\/huggingface\.co\/csukuangfj\/vosk-models\/resolve\/[a-f0-9]{40}\/asr\/\w+\/vosk-model-small-[\w.-]+\.zip$/);
    assert.match(file.sha256, /^[0-9a-f]{64}$/);
    assert.ok(file.bytes > 0);
  }
});

test('the real WASM runtime rejects a corrupt ZIP', async () => {
  assert.ok(WebAssembly.validate(assets['vosk.wasm']));
  const files = { 'model.zip': Uint8Array.of(1, 2, 3) };
  await assert.rejects(open({ assets, files }), /zip|archive/i);
});

test('interim, timestamped final and trailing results arrive in order, once', async () => {
  const mock = {
    'fflate.js': Buffer.from('self.fflate = {unzipSync: () => ({"am/final.mdl": []})};'),
    'vosk.wasm': Uint8Array.of(1),
    'vosk.js': Buffer.from(`
      const LoadVosk = () => ({
        FS: {mkdir() {}, mkdirTree() {}, writeFile() {}, unlink() {}}, SetLogLevel() {},
        Model: class {}, HEAPF32: new Float32Array(1601), _malloc: () => 4,
        Recognizer: class {
          SetWords() {}
          AcceptWaveform() { return this.ready = !this.ready; }
          Result() { return '{"text":"会议 开始","result":[{"start":0.01,"end":0.09}]}'; }
          PartialResult() { return '{"partial":"hello"}'; }
          FinalResult() { return '{"text":"hello world"}'; }
        },
      });
    `),
  };
  const events = [];
  const instance = await open({
    assets: mock, files: { 'model.zip': Uint8Array.of(1) },
    interim: text => events.push(text), final: (...args) => events.push(args), error: assert.fail,
  });
  instance.push(new Int16Array(3200));
  await Promise.all([instance.finish(), instance.finish()]);
  instance.push(new Int16Array(1600));
  instance.dispose();
  assert.deepEqual(events, [['会议开始', 10, 90], 'hello', ['hello world', 90, 200]]);
});

const fixture = process.env.VOSK_TEST_MODEL;
test('catalog ZIP loads and decodes silence entirely offline', {skip: !fixture}, async () => {
  const zip = new Uint8Array(readFileSync(fixture));
  const hash = createHash('sha256').update(zip).digest('hex');
  assert.ok(catalog.packs.some(p => p.files[0].sha256 === hash));
  const session = await open({
    files: { 'model.zip': zip }, assets, interim: assert.fail, final: assert.fail, error: assert.fail,
  });
  for (let i = 0; i < 40; i++) session.push(new Int16Array(1600));
  await session.finish();
  session.dispose();
});
