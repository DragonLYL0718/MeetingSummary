// Generate the checked-in catalog. No Remote Settings call is made by the app.
import { readFile, writeFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
import { strict as assert } from 'node:assert';

const endpoint = 'https://firefox.settings.services.mozilla.com/v1/buckets/main/collections/translations-models-v2/records';
const cdn = 'https://firefox-settings-attachments.cdn.mozilla.net/';
const filename = new URL('../assets/local/translation/catalog.json', import.meta.url);
const names = new Intl.DisplayNames('en', { type: 'language' });

function language(code) {
  return code === 'zh-Hans' ? 'zh' : code;
}

function label(code) {
  return code === 'zh' ? 'Chinese (Simplified)' : names.of(code);
}

function autonym(code) {
  if (code === 'zh') return '简体中文';
  if (code === 'zh-Hant') return '繁體中文';
  return new Intl.DisplayNames(code, { type: 'language' }).of(code);
}

function resource(record) {
  const { fileType, attachment, decompressedSize } = record;
  assert(['model', 'lex', 'vocab', 'srcvocab', 'trgvocab'].includes(fileType));
  if (fileType === 'model') assert(record.name.endsWith('.intgemm.alphas.bin'));
  assert(/^main-workspace\/translations-models-v2\/[a-z0-9-]+\.zst$/.test(attachment.location));
  assert(/^[a-f0-9]{64}$/.test(attachment.hash));
  assert(Number.isSafeInteger(attachment.size) && attachment.size > 0);
  assert(Number.isSafeInteger(decompressedSize) && decompressedSize > 0 && decompressedSize <= 100_000_000);
  // Encode the uncompressed length for a single bounded allocation in the worker.
  return {
    name: fileType + '.' + decompressedSize + '.zst',
    url: cdn + attachment.location,
    bytes: attachment.size,
    sha256: attachment.hash,
  };
}

export function catalog(records) {
  const groups = new Map();
  for (const r of records) {
    // Use the same small-memory variant on all platforms when available.
    // Do not admit preview channels, future schemas or unrecognized filters.
    if (!['', "env.appinfo.OS == 'Android'"].includes(r.filter_expression)) continue;
    if (!/^3\.\d+$/.test(r.version)) continue;
    const source = language(r.sourceLanguage);
    const target = language(r.targetLanguage);
    assert(/^[a-z]{2,3}(-Hant)?$/.test(source) && /^[a-z]{2,3}(-Hant)?$/.test(target));
    const id = 'moz-' + source + '-' + target;
    const minor = Number(r.version.split('.')[1]);
    const current = groups.get(id);
    if (!current || minor > current.minor) {
      groups.set(id, { id, source, target, minor, records: [r] });
    } else if (minor === current.minor) {
      current.records.push(r);
    }
  }
  const packs = [];
  for (const id of [...groups.keys()].sort()) {
    const { source, target, records } = groups.get(id);
    const roles = records.map(r => r.fileType).sort().join(',');
    assert(roles === 'lex,model,vocab' || roles === 'lex,model,srcvocab,trgvocab',
      'Incomplete or ambiguous model: ' + id);
    packs.push({
      id, source, target, name: label(source) + ' → ' + label(target),
      sourceName: autonym(source), targetName: autonym(target),
      version: records[0].version,
      license: 'MPL-2.0',
      files: records.map(resource).sort((a, b) => a.name.localeCompare(b.name, 'en')),
    });
  }
  assert(groups.has('moz-en-zh') && groups.has('moz-ja-en'));
  return { assets: ['engine.wasm', 'bergamot.js', 'fzstd.js'], packs };
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const snapshot = process.argv[2];
  const result = snapshot ? JSON.parse(await readFile(snapshot, 'utf8')) : await download();
  const output = catalog(result.data);
  await writeFile(filename, JSON.stringify(output, null, 2) + '\n');
  console.log('Translation packs:', output.packs.length);
}

async function download() {
  const res = await fetch(endpoint);
  if (!res.ok) throw new Error('Remote Settings returned ' + res.status);
  return res.json();
}
