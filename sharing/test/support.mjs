import { createCipheriv, pbkdf2Sync, randomBytes } from 'node:crypto';

export const random = size => randomBytes(size).toString('base64url');

export function client() {
  const id = random(16);
  const token = random(32);
  const key = random(32);
  const salt = random(16);
  const hash = '#' + id + '.' + key;
  const url = '/api/shares/' + id;
  function seal(document, password = '') {
    const rawKey = Buffer.from(key, 'base64url');
    const nonce = randomBytes(12);
    const secret = password
      ? pbkdf2Sync(password, Buffer.concat([Buffer.from(salt, 'base64url'), rawKey]), 600000, 32, 'sha256')
      : rawKey;
    const cipher = createCipheriv('aes-256-gcm', secret, nonce);
    cipher.setAAD(Buffer.from(id));
    return Buffer.concat([
      nonce, cipher.update(JSON.stringify(document)), cipher.final(), cipher.getAuthTag(),
    ]).toString('base64url');
  }

  function request(method = 'GET', body, { bearer = token, origin = 'http://127.0.0.1', headers = {} } = {}) {
    return new Request(origin + url, {
      method,
      headers: {
        ...method !== 'GET' && { Authorization: 'Bearer ' + bearer },
        ...body && { 'Content-Type': 'application/json' },
        ...headers,
      },
      body: body && JSON.stringify(body),
    });
  }
  return { id, token, key, salt, hash, url, seal, request };
}
