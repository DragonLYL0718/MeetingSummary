// Inputs use unpadded base64url, matching the Dart client.
function bytes(value) {
  return Uint8Array.from(atob(value.replaceAll('-', '+').replaceAll('_', '/')), c => c.charCodeAt(0));
}

export function parseFragment(hash) {
  const match = /^#([A-Za-z0-9_-]{21}[AQgw])\.([A-Za-z0-9_-]{42}[AEIMQUYcgkosw048])$/.exec(hash);
  return match && { id: match[1], key: bytes(match[2]) };
}

export async function decryptSummary(link, envelope, password) {
  const utf8 = new TextEncoder();
  const cipher = 'AES-GCM';
  const rawKey = link.key;
  let key;
  if (envelope.salt) {
    if (!password) throw new Error('Missing password');
    const material = await crypto.subtle.importKey('raw', utf8.encode(password), 'PBKDF2', false, ['deriveKey']);
    const salt = new Uint8Array([...bytes(envelope.salt), ...rawKey]);
    key = await crypto.subtle.deriveKey(
      { name: 'PBKDF2', hash: 'SHA-256', iterations: 600000, salt }, material,
      { name: cipher, length: 256 }, false, ['decrypt']
    );
  } else {
    key = await crypto.subtle.importKey('raw', rawKey, cipher, false, ['decrypt']);
  }
  const box = bytes(envelope.box);
  const payload = await crypto.subtle.decrypt(
    { name: cipher, iv: box.subarray(0, 12), additionalData: utf8.encode(link.id) }, key, box.subarray(12)
  );
  return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(payload));
}
