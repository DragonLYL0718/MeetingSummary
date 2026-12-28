// Node 22. Only a manually approved main build gets the signing key.
import { createHash, createPrivateKey, createPublicKey, sign, verify } from 'node:crypto';
import { createReadStream } from 'node:fs';
import { readFile, stat, writeFile } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const repository = 'DragonLYL0718/MeetingSummary';
const packages = ['MeetingSummary.apk', 'MeetingSummary-Setup-x64.exe'];

export function versionOf(pubspec) {
  const match = /^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$/m.exec(pubspec);
  if (!match) throw Error('Expected a stable pubspec version with a build number.');
  const [, version, number] = match;
  const build = Number(number);
  for (const part of [...version.split('.'), number]) {
    if (String(Number(part)) !== part || Number(part) > 65535) throw Error('Invalid Windows version.');
  }
  if (!build) throw Error('Missing positive build number.');
  return { version, build };
}

function checkPrevious(envelope, key, version, build) {
  const bytes = Buffer.from(envelope.payload, 'base64');
  if (!verify(null, bytes, key, Buffer.from(envelope.signature, 'base64'))) {
    throw Error('Previous release signature mismatch.');
  }
  const old = JSON.parse(bytes);
  if (old.repository !== repository || !(build > old.build) ||
      version.localeCompare(old.version, 'en', { numeric: true }) <= 0) {
    throw Error('Increase both the version and build number in pubspec.yaml.');
  }
}

export async function prepareRelease(directory, pubspec, notes, publicKey, secret, previous) {
  const { version, build } = versionOf(pubspec);
  if (!notes?.trim() || notes.length > 8000) throw Error('Supply release notes (1 to 8000 characters).');
  const privateKey = createPrivateKey({ key: Buffer.from(secret, 'base64'), format: 'der', type: 'pkcs8' });
  const key = createPublicKey(privateKey);
  if (key.asymmetricKeyType !== 'ed25519' ||
      Buffer.from(key.export({ format: 'jwk' }).x, 'base64url').toString('base64') !== publicKey) {
    throw Error('The manifest key does not match the public key embedded in the builds.');
  }
  if (previous) checkPrevious(previous, key, version, build);
  const assets = {};
  for (const name of packages) {
    const path = join(directory, name);
    const bytes = (await stat(path)).size;
    if (bytes < 1 || bytes > 1024 ** 3) throw Error('Invalid installer size.');
    const hash = createHash('sha256');
    for await (const chunk of createReadStream(path)) hash.update(chunk);
    assets[name] = { bytes, sha256: hash.digest('hex') };
  }
  const payload = Buffer.from(JSON.stringify({ repository, version, build, notes: notes.trim(), assets }));
  const envelope = {
    payload: payload.toString('base64'),
    signature: sign(null, payload, privateKey).toString('base64'),
  };
  await writeFile(join(directory, 'updates.json'), JSON.stringify(envelope) + '\n');
  await writeFile(join(directory, 'SHA256SUMS'), packages.map(name => assets[name].sha256 + '  ' + name + '\n').join(''));
  return 'v' + version;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  const env = process.env;
  const old = process.argv[2] ? JSON.parse(await readFile(process.argv[2], 'utf8')) : undefined;
  const tag = await prepareRelease('build/distribution', await readFile('pubspec.yaml', 'utf8'),
    env.RELEASE_NOTES, env.MEETING_UPDATE_PUBLIC_KEY, env.MEETING_UPDATE_PRIVATE_KEY, old);
  console.log(tag);
}
