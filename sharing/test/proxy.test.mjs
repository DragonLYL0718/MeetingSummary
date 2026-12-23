import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

test('build proxies only shares and clears the rewrite if the operator removes the origin', t => {
  const cwd = mkdtempSync(join(tmpdir(), 'meeting-share-proxy-'));
  t.after(() => rmSync(cwd, { recursive: true, force: true }));
  mkdirSync(join(cwd, 'build/web'), { recursive: true });
  const script = fileURLToPath(new URL('../../app/tool/configure_share_proxy.mjs', import.meta.url));
  const run = origin => spawnSync(process.execPath, [script], { cwd, env: { SHARE_WORKER_ORIGIN: origin } });
  const config = () => JSON.parse(readFileSync(join(cwd, 'build/web/vercel.json'), 'utf8'));
  const origin = 'https://share.example.test';
  assert.equal(run(origin).status, 0);
  const entry = config().headers.find(rule => rule.source === '/share/');
  const headers = Object.fromEntries(entry.headers.map(h => [h.key, h.value]));
  assert.match(headers['Cache-Control'], /no-transform/);
  assert.equal(headers['Referrer-Policy'], 'no-referrer');
  assert.equal(headers['Content-Security-Policy'], "frame-ancestors 'none'");
  const reader = readFileSync(new URL('../../app/web/share/index.html', import.meta.url), 'utf8');
  assert.match(reader, /<script data-cfasync="false" type="module" src="\/share\/reader\.js">/);
  assert.deepEqual(config().rewrites, [{ source: '/api/shares/:id', destination: origin + '/api/shares/:id' }]);
  for (const invalid of ['http://share.example.test', origin + '/track', 'https://user@example.test']) {
    assert.notEqual(run(invalid).status, 0);
  }
  assert.equal(run('').status, 0);
  assert.deepEqual(config().rewrites, []);
});
