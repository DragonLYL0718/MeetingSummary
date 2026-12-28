import assert from 'node:assert/strict';
import { createHash, generateKeyPairSync, verify } from 'node:crypto';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { prepareRelease, versionOf } from './release.mjs';

test('accept only canonical, stable versions shared by both native installers', () => {
  assert.deepEqual(versionOf('version: 1.10.2+18'), { version: '1.10.2', build: 18 });
  for (const invalid of ['1.2.3+0', 'v1.0.0+4', '1.2.3-beta+2', '1.2.3+65536', '1.02.0+3', '70000.0.0+4']) {
    assert.throws(() => versionOf('version: ' + invalid));
  }
});

test('sign both artifacts, preserve notes and reject downgrades or key changes', async t => {
  const dir = await mkdtemp(join(tmpdir(), 'ms-release-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const { privateKey, publicKey } = generateKeyPairSync('ed25519');
  const pin = Buffer.from(publicKey.export({ format: 'jwk' }).x, 'base64url').toString('base64');
  const secret = privateKey.export({ format: 'der', type: 'pkcs8' }).toString('base64');
  const create = (version, previous, key = pin) =>
    prepareRelease(dir, 'version: ' + version, 'Test update', key, secret, previous);
  await assert.rejects(create('1.9.0+2'), /ENOENT/);
  for (const name of ['MeetingSummary.apk', 'MeetingSummary-Setup-x64.exe']) {
    await writeFile(join(dir, name), name);
  }
  assert.equal(await create('1.9.0+2'), 'v1.9.0');
  const manifest = JSON.parse(await readFile(join(dir, 'updates.json')));
  const payload = Buffer.from(manifest.payload, 'base64');
  assert.ok(verify(null, payload, publicKey, Buffer.from(manifest.signature, 'base64')));
  const data = JSON.parse(payload);
  assert.equal(data.notes, 'Test update');
  assert.equal(Object.keys(data.assets).length, 2);
  for (const [name, asset] of Object.entries(data.assets)) {
    assert.equal(asset.bytes, name.length);
    assert.equal(asset.sha256, createHash('sha256').update(name).digest('hex'));
  }
  await assert.rejects(create('1.10.0+2', manifest), /Increase/);
  await assert.rejects(create('1.8.0+4', manifest), /Increase/);
  await assert.rejects(create('1.9.0+5', manifest), /Increase/);
  await assert.rejects(create('1.10.0+3', manifest, ''), /key/);
  await assert.rejects(create('1.10.0+3', { ...manifest, signature: '' }), /signature/);
  assert.equal(await create('1.10.0+3', manifest), 'v1.10.0');
});
