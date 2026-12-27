// node --test tool/translation_test.mjs
// Optional integration: set BERGAMOT_MODELS to a directory with moz-en-zh/
// and moz-ja-en/ (original catalog filenames), and install Playwright in NODE_PATH.
// Choose BERGAMOT_BROWSER=webkit or use the default installed Chrome.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const base = fileURLToPath(new URL('../assets/local/translation/', import.meta.url));
const { assets, packs } = JSON.parse(await readFile(join(base, 'catalog.json'), 'utf8'));
const digest = data => createHash('sha256').update(data).digest('hex');

test('Bergamot release and bundled loader are pinned together', async () => {
  const hashes = {
    'engine.wasm': 'f38ef807636a7c994afedaab7ff8ffe0d590d21897f05139f747b80fd7bbe926',
    'bergamot.js': 'faff1ef6285b0d26f01787776fd49299dfb756ecb9688aa990c250e66797b47d',
    'fzstd.js': 'fbea1c25c4413b620ca3f59e6037d9f6c675c5c7f690e4d660143188f686461d',
  };
  assert.deepEqual(assets, Object.keys(hashes));
  for (const name of assets) assert.equal(digest(await readFile(join(base, name))), hashes[name]);
});

test('each released translation direction includes a full model, lexicon and vocabulary', () => {
  const ids = new Set(packs.map(p => p.id));
  assert.equal(ids.size, packs.length);
  for (const id of ['moz-en-zh', 'moz-en-zh-Hant', 'moz-ko-en', 'moz-ja-en']) assert(ids.has(id));
  for (const p of packs) {
    assert(ids.has('moz-' + p.target + '-' + p.source));
    assert.match(p.version, /^3\./);
    const roles = p.files.map(file => file.name.split('.')[0]).sort().join(',');
    assert(['lex,model,vocab', 'lex,model,srcvocab,trgvocab'].includes(roles));
    for (const file of p.files) {
      assert.equal(new URL(file.url).origin, 'https://firefox-settings-attachments.cdn.mozilla.net');
      assert.match(file.sha256, /^[a-f0-9]{64}$/);
      assert(file.bytes > 0);
    }
  }
});

const dir = process.env.BERGAMOT_MODELS;
test('offline direct and pivot translation with real Mozilla weights', {
  skip: !dir, timeout: 90000,
}, async t => {
  const { webkit, chromium } = createRequire(import.meta.url)('playwright');
  const safari = process.env.BERGAMOT_BROWSER === 'webkit';
  const browser = await (safari ? webkit.launch() : chromium.launch({ channel: 'chrome' }));
  t.after(() => browser.close());
  const page = await browser.newPage();
  const routes = new Map(assets.map(a => ['/' + a, join(base, a)]));
  const models = packs.filter(p => ['moz-en-zh', 'moz-ja-en'].includes(p.id));
  for (const p of models) {
    for (const f of p.files) {
      const path = join(dir, p.id, f.name);
      assert.equal(digest(await readFile(path)), f.sha256);
      routes.set('/' + p.id + '/' + f.name, path);
    }
  }
  await page.route(/^https?:/, route => {
    const url = new URL(route.request().url());
    if (url.origin !== 'https://local.test') return route.abort();
    if (url.pathname === '/') return route.fulfill({ contentType: 'text/html', body: '<!DOCTYPE html>' });
    const path = routes.get(url.pathname);
    return path ? route.fulfill({ path }) : route.abort();
  });
  await page.goto('https://local.test');
  await page.addScriptTag({ path: join(base, 'engine.js') });
  await page.evaluate(async ({ assets, models }) => {
    const bytes = async url => new Uint8Array(await (await fetch(url)).arrayBuffer());
    const bundled = {};
    for (const a of assets) bundled[a] = await bytes(a);
    globalThis.models = {};
    for (const p of models) {
      const files = {};
      for (const f of p.files) files[f.name] = await bytes(p.id + '/' + f.name);
      globalThis.models[p.id] = { ...p, files, assets: bundled };
    }
  }, { assets, models });
  routes.clear();
  // WebKit's offline emulation blocks even local blob: URLs. In both browsers
  // intercept all HTTP requests and verify inference makes none.
  if (!safari) await page.context().setOffline(true);
  const requests = [];
  page.on('request', r => { if (/^https?:/.test(r.url())) requests.push(r.url()); });
  const result = await page.evaluate(async () => {
    const en = await localTranslation.open(models['moz-en-zh']);
    const ja = await localTranslation.open(models['moz-ja-en']);
    const bridge = await ja.translate('明日の会議は午後三時に始まります。');
    const [direct, pivot] = await Promise.all([
      en.translate('The meeting starts at three tomorrow.'), en.translate(bridge),
    ]);
    ja.dispose();
    en.dispose();
    const closed = await en.translate('Hello').then(() => false, () => true);
    return { direct, bridge, pivot, closed };
  });
  assert.match(result.direct, /会议/);
  assert.match(result.bridge, /meeting/i);
  assert.match(result.pivot, /会议/);
  assert(result.closed);
  assert.deepEqual(requests, []);
});
