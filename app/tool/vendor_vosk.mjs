// Rebuild bundled code and metadata only. No model is embedded in the app.
// In a scratch directory, npm install --ignore-scripts vosk-browser@0.0.8 fflate@0.8.4
// Save https://alphacephei.com/vosk/models/model-list.json as official.json,
// https://huggingface.co/api/models/csukuangfj/vosk-models?blobs=true as models.json,
// and COPYING and NOTICE from https://github.com/ccoreilly/vosk-browser.
// Then run node tool/vendor_vosk.mjs /path/to/scratch from app/.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const output = new URL('../assets/local/speech/', import.meta.url);
function read(file, hash) {
  const bytes = readFileSync(join(process.argv[2], file));
  if (hash) assert.equal(createHash('sha256').update(bytes).digest('hex'), hash, file);
  return bytes.toString('utf8');
}
const write = (file, bytes) => writeFileSync(new URL(file, output), bytes);

// Extract just the Emscripten runtime from the pinned npm package. The
// original worker downloads tarballs and maintains a separate IndexedDB cache.
// Our worker receives verified ZIPs from the app and uses memory only.
const dist = read('node_modules/vosk-browser/dist/vosk.js',
  '29504515526e974f4cb053cf08811c4de5fb2a74007c0a5a957db50eaa8d5d0c');
const embedded = dist.split("WorkerFactory = createBase64WorkerFactory('")[1].split("'")[0];
const worker = Buffer.from(embedded, 'base64').toString('utf8');
const runtime = worker.slice(worker.indexOf('var voskWasm'), worker.indexOf('var ClientMessage'));
const start = runtime.indexOf('AGFzbQ');
const end = runtime.indexOf('"', start);
const wasm = Buffer.from(runtime.slice(start, end), 'base64');
assert.ok(WebAssembly.validate(wasm));
write('vosk.wasm', wasm);
write('vosk.js', '// Modified vosk-browser 0.0.8 loader. WASM supplied in memory. See NOTICE.txt.\n' +
  (runtime.slice(0, start) + runtime.slice(end)).replace(/[ \t]+$/gm, '').trim() + '\n');
write('fflate.js', '// fflate 0.8.4 (MIT). See NOTICE.txt.\n' +
  read('node_modules/fflate/umd/index.js',
    'f1207c7b7730d0138d47f46498c8fcfbf55dcfd0a9c76aeafa3c9c1d8b0abc60').trim() + '\n');

const notices = [
  'MeetingSummary offline speech recognition\n\n' +
  'vosk-browser 0.0.8 (https://github.com/ccoreilly/vosk-browser)\n' +
  'The embedded WebAssembly binary is unchanged. The Emscripten loader has\n' +
  'been extracted to accept the binary separately. MeetingSummary supplies\n' +
  'a new memory-only worker that reads Vosk ZIP files with fflate 0.8.4\n' +
  '(https://github.com/101arrowz/fflate).\n\n' +
  'Model weights are not bundled. See https://alphacephei.com/vosk/models\n' +
  'for the original Vosk models and individual licenses. catalog.json pins\n' +
  'the corresponding ZIP files from https://huggingface.co/csukuangfj/vosk-models.',
  read('NOTICE', '31dac6be41950e1c649686f51a1fe1b47c9cdcd993def80bd104f85df2badd5c'),
  read('COPYING', 'bb618af833c817ab01c1564bd3ec75ba4b4f9cf30910a4a2168e30a674ee8cc6'),
  'fflate\n\n' + read('node_modules/fflate/LICENSE'),
];
write('NOTICE.txt', notices.map(n => n.trimEnd().replace(/[ \t]+$/gm, '')).join('\n\n') + '\n');

// One explicitly reviewed small pack per language. The Arabic pack is Tunisian.
// Check licenses against https://alphacephei.com/vosk/models before changing.
const languages = {
  zh: ['cn-0.22', '普通话'], en: ['en-us-0.15', 'English (US)'],
  ja: ['ja-0.22', '日本語'], ko: ['ko-0.22', '한국어'],
  fr: ['fr-0.22', 'Français'], de: ['de-0.15', 'Deutsch'],
  es: ['es-0.42', 'Español'], pt: ['pt-0.3', 'Português'],
  ru: ['ru-0.22', 'Русский'], ar: ['ar-tn-0.1-linto', 'العربية (تونس)'],
  ca: ['ca-0.4', 'Català'], cs: ['cs-0.4-rhasspy', 'Čeština', 'MIT'],
  eo: ['eo-0.42', 'Esperanto'], fa: ['fa-0.42', 'فارسی'],
  gu: ['gu-0.42', 'ગુજરાતી'], hi: ['hi-0.22', 'हिन्दी'], it: ['it-0.22', 'Italiano'],
  ka: ['ka-0.42', 'ქართული'], kk: ['kz-0.42', 'Қазақша'], ky: ['ky-0.42', 'Кыргызча'],
  nl: ['nl-0.22', 'Nederlands'], pl: ['pl-0.22', 'Polski'],
  sv: ['sv-rhasspy-0.15', 'Svenska', 'MIT'], te: ['te-0.42', 'తెలుగు'],
  tg: ['tg-0.22', 'Тоҷикӣ'], tr: ['tr-0.3', 'Türkçe'], uk: ['uk-v3-small', 'Українська'],
  uz: ['uz-0.22', 'O‘zbekcha'], vi: ['vn-0.4', 'Tiếng Việt'],
};
const origin = JSON.parse(read('official.json'));
const mirror = JSON.parse(read('models.json'));
assert.equal(mirror.sha, '0f8c7eea006dc9fe0affb33abfa3fee5934e2df4');
const labels = new Intl.DisplayNames('en', { type: 'language' });
const variants = { zh: 'Chinese (Mandarin)', en: 'English (US)', ar: 'Arabic (Tunisia)' };
const packs = Object.entries(languages).map(([source, [suffix, sourceName, license = 'Apache-2.0']]) => {
  const model = 'vosk-model-small-' + suffix;
  const official = origin.find(row => row.name === model && row.obsolete === 'false');
  const archive = mirror.siblings.find(row => row.rfilename.endsWith('/' + model + '.zip'));
  assert.equal(official.size, archive.lfs.size, model);
  assert.match(archive.lfs.sha256, /^[a-f0-9]{64}$/);
  const url = 'https://huggingface.co/csukuangfj/vosk-models/resolve/' + mirror.sha + '/' + archive.rfilename;
  return {
    id: 'vosk-' + source, source, name: variants[source] ?? labels.of(source), sourceName,
    version: official.version, license,
    files: [{ name: 'model.zip', url, bytes: official.size, sha256: archive.lfs.sha256 }],
  };
});
write('catalog.json', JSON.stringify({ assets: ['vosk.js', 'vosk.wasm', 'fflate.js'], packs }, null, 2) + '\n');
