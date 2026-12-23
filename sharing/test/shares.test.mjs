import assert from 'node:assert/strict';
import test from 'node:test';
import { decryptSummary, parseFragment } from '../../app/web/share/crypto.mjs';
import worker from '../worker.mjs';
import { fixture } from '../dev.mjs';
import { client, random } from './support.mjs';

const document = { title: '合成测试', lang: 'zh-Hans', tldr: 'Review on Friday.' };
function setup(t) {
  const { sqlite, env } = fixture();
  t.after(() => sqlite.close());
  const c = client();
  const body = { box: c.seal(document), salt: '', expiresAt: 0, revision: 10 };
  const send = (...args) => worker.fetch(c.request(...args), env);
  return { sqlite, env, c, body, send };
}

test('public read exposes only the current encrypted envelope and timestamps', async t => {
  const { sqlite, c, body, send } = setup(t);
  assert.equal((await send()).status, 404);
  const created = await send('POST', body);
  assert.equal(created.status, 201);
  assert.deepEqual(await created.json(), { ok: true });
  const response = await send();
  assert.equal(response.status, 200);
  assert.match(response.headers.get('Cache-Control'), /no-store/);
  const row = await response.json();
  assert.ok(row.updatedAt > 0);
  assert.deepEqual(row, { ...body, updatedAt: row.updatedAt });
  assert.deepEqual(await decryptSummary(parseFragment(c.hash), row), document);
  const stored = JSON.stringify(sqlite.prepare('SELECT * FROM shares').get());
  for (const value of [c.id, c.key, c.token, document.title]) assert.ok(!stored.includes(value));
});

test('unlock requires full link and optional password, with id authenticated', async t => {
  const { c, body, send } = setup(t);
  const pass = '例文-phrase-🔒';
  const sealed = { ...body, box: c.seal(document, pass), salt: c.salt };
  assert.equal((await send('POST', sealed)).status, 201);
  const row = await (await send()).json();
  const link = parseFragment(c.hash);
  assert.deepEqual(await decryptSummary(link, row, pass), document);
  await assert.rejects(decryptSummary(link, row, ''));
  await assert.rejects(decryptSummary(link, row, 'unrelated'));
  await assert.rejects(decryptSummary({ ...link, id: random(16) }, row, pass));
  await assert.rejects(decryptSummary(parseFragment(client().hash), row, pass));
  assert.equal(parseFragment(c.hash + '.suffix'), null);
  assert.equal(parseFragment('#' + c.id), null);
});

test('management token is distinct from reading key and cannot cross links', async t => {
  const { c, body, send } = setup(t);
  await send('POST', body);
  for (const bearer of [c.key, client().token]) {
    assert.equal((await send('POST', body, { bearer })).status, 403);
    assert.equal((await send('PUT', { box: body.box, revision: 11 }, { bearer })).status, 403);
    assert.equal((await send('PATCH', { expiresAt: 0 }, { bearer })).status, 403);
    assert.equal((await send('DELETE', null, { bearer })).status, 403);
  }
  assert.equal((await send('DELETE', null, { bearer: '' })).status, 401);
  assert.equal((await send()).status, 200);
});

test('newer revision wins and content updates cannot change the expiry', async t => {
  const { c, body, send } = setup(t);
  await send('POST', body);
  const expiresAt = Date.now() + 86400000;
  assert.equal((await send('PATCH', { expiresAt })).status, 200);
  const latest = { box: c.seal({ title: 'Updated' }), revision: 12 };
  assert.equal((await send('PUT', latest)).status, 200);
  for (const revision of [11, 12]) {
    const stale = await send('PUT', { box: body.box, revision });
    assert.equal(stale.status, 409);
    assert.equal((await stale.json()).revision, latest.revision);
  }
  assert.equal((await send('POST', body)).status, 409);
  const row = await (await send()).json();
  assert.equal(row.box, latest.box);
  assert.equal(row.expiresAt, expiresAt);
  assert.equal((await send('PATCH', { expiresAt: 0 })).status, 200);
  assert.equal((await (await send()).json()).expiresAt, 0);
});

for (const mode of ['expired', 'revoked']) {
  test(mode + ' links cannot be recreated or revived by retries', async t => {
    const { env, sqlite, body, send } = setup(t);
    await send('POST', body);
    if (mode === 'expired') {
      sqlite.exec('UPDATE shares SET expires_at=1');
    } else {
      assert.equal((await send('DELETE')).status, 200);
    }
    assert.equal((await send()).status, 404);
    assert.equal((await send('PATCH', { expiresAt: 0 })).status, 410);
    assert.equal((await send('PUT', { box: body.box, revision: 999 })).status, 410);
    assert.equal((await send('POST', body)).status, 410);
    await worker.scheduled(null, env);
    const { id_hash, ...rest } = sqlite.prepare('SELECT * FROM shares').get();
    assert.ok(id_hash);
    assert.ok(Object.values(rest).every(v => v === null));
    assert.equal((await send('POST', body)).status, 410);
    assert.equal((await send('DELETE')).status, 410);
  });
}

test('reject excess fields, malformed requests, oversized and expired uploads', async t => {
  const { env, body, send } = setup(t);
  for (const field of [{ prompt: 'private' }, { salt: 'bad' }, { box: '' }, { revision: 1.5 }, { expiresAt: 1 }]) {
    assert.equal((await send('POST', { ...body, ...field })).status, 400);
  }
  assert.equal((await send('POST', { ...body, box: 'a'.repeat(512 * 1024) })).status, 413);
  assert.equal((await send('POST', body, { headers: { 'Content-Type': 'text/plain' } })).status, 415);
  assert.equal((await worker.fetch(new Request('https://example.test/api/shares'), env)).status, 404);
  assert.equal((await send()).status, 404);
});

test('restrict browser origins, apply limits and return safe errors on storage failure', async t => {
  const { env, body, send } = setup(t);
  const headers = { Origin: env.ALLOWED_ORIGINS };
  const options = await send('OPTIONS', null, { headers });
  assert.equal(options.status, 204);
  assert.equal(options.headers.get('Access-Control-Allow-Origin'), headers.Origin);
  assert.equal((await send('GET', null, { headers: { Origin: 'https://example.test' } })).status, 403);
  env.CREATES = { limit: async () => ({ success: false }) };
  assert.equal((await send('POST', body)).status, 429);
  env.DB = { prepare: () => { throw new Error('private'); } };
  const unavailable = await send();
  assert.equal(unavailable.status, 503);
  assert.deepEqual(await unavailable.json(), { error: 'service_unavailable' });
});
