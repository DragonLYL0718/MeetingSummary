// Run from app/ with Node 22+, Chrome and Flutter on PATH:
// VOSK_TEST_MODEL=<English ZIP> BERGAMOT_MODELS=<folder> node tool/local_browser_test.mjs
// The folder holds moz-ja-en/ and moz-en-zh/ with the catalog filenames.
// Optionally set VOSK_TEST_WAV to the official 16 kHz digit fixture:
// https://github.com/alphacep/vosk-api/blob/master/python/example/test.wav
// Only verified fixtures are served over a temporary loopback socket.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { once } from 'node:events';
import { createReadStream } from 'node:fs';
import { readFile, stat } from 'node:fs/promises';
import { createServer } from 'node:http';
import { join } from 'node:path';

const { VOSK_TEST_MODEL: speech, BERGAMOT_MODELS: models, VOSK_TEST_WAV: sample } = process.env;
assert(speech && models, 'Set VOSK_TEST_MODEL and BERGAMOT_MODELS before starting the browser test.');
const files = new Map();
const bundled = ['runtime.js'];
for (const kind of ['speech', 'translation']) {
  const catalog = JSON.parse(await readFile('assets/local/' + kind + '/catalog.json', 'utf8'));
  for (const entry of ['engine.js', 'catalog.json', ...catalog.assets]) bundled.push(kind + '/' + entry);
  for (const pack of catalog.packs.filter(p => ['vosk-en', 'moz-ja-en', 'moz-en-zh'].includes(p.id))) {
    for (const file of pack.files) {
      const path = kind === 'speech' ? speech : join(models, pack.id, file.name);
      const hash = createHash('sha256');
      for await (const chunk of createReadStream(path)) hash.update(chunk);
      assert.equal(hash.digest('hex'), file.sha256, 'Unexpected content of ' + path);
      files.set('/' + file.sha256, { path, bytes: file.bytes });
    }
  }
}
for (const entry of bundled) {
  const path = 'assets/local/' + entry;
  files.set('/' + path, { path, bytes: (await stat(path)).size });
}
if (sample) {
  // Never serve a private recording supplied in place of the public fixture.
  const wav = await readFile(sample);
  assert.equal(createHash('sha256').update(wav).digest('hex'),
    'dcfea5712c43a43ba7ae8083afb39d36993e5a69c46e88b68aaa72b65cb615bb');
  const start = wav.indexOf('data') + 8;
  files.set('/digits.pcm', { path: sample, start, bytes: wav.length - start });
}
const served = new Set();
const server = createServer((req, res) => {
  const file = files.get(req.url);
  const origin = req.headers.origin ?? '';
  if (!file || req.method !== 'GET' || !/^http:\/\/(localhost|127\.0\.0\.1):\d+$/.test(origin)) {
    res.writeHead(404).end();
    return;
  }
  served.add(req.url);
  res.writeHead(200, {
    'Content-Type': 'application/octet-stream',
    'Content-Length': file.bytes,
    'Cache-Control': 'no-store',
    'Access-Control-Allow-Origin': origin,
  });
  createReadStream(file.path, { start: file.start }).on('error', () => res.destroy()).pipe(res);
  if (served.size === files.size) server.close();
});
server.listen(0, '127.0.0.1');
await once(server, 'listening');
try {
  const child = spawn(process.env.FLUTTER_BIN ?? 'flutter', [
    'test', '--no-pub', '--platform', 'chrome', '--reporter', 'expanded',
    '--dart-define=MODEL_FIXTURE_PORT=' + server.address().port,
    '--dart-define=HAS_VOSK_SAMPLE=' + Boolean(sample),
    'test/local_browser_test.dart',
  ], { stdio: 'inherit' });
  const [exit] = await once(child, 'exit');
  if (exit !== 0) process.exitCode = exit ?? 1;
  else assert.equal(served.size, files.size, 'Expected every model to be loaded through Flutter.');
} finally {
  if (server.listening) server.close();
  server.closeAllConnections();
}
