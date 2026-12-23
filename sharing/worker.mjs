// The reader key and password never reach this Worker. The independent
// management secret is sent as a bearer token and only its digest is stored.
const maxBytes = 512 * 1024;
const methods = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE'];
const live = 'box IS NOT NULL AND (expires_at = 0 OR expires_at > ?)';
const clear = 'owner_hash=NULL, box=NULL, salt=NULL, revision=NULL, updated_at=NULL, expires_at=NULL';
const idPattern = /^\/api\/shares\/([A-Za-z0-9_-]{21}[AQgw])$/;
const tokenPattern = /^Bearer ([A-Za-z0-9_-]{42}[AEIMQUYcgkosw048])$/i;
const saltPattern = /^[A-Za-z0-9_-]{21}[AQgw]$/;

async function digest(value) {
  const hash = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(value));
  return btoa(String.fromCharCode(...new Uint8Array(hash)));
}

class Failure extends Error {
  constructor(status, code, data = {}) {
    super(code);
    this.status = status;
    this.body = { error: code, ...data };
  }
}

async function readBody(request) {
  if (!/^application\/json(?:;|$)/i.test(request.headers.get('Content-Type') ?? '')) {
    throw new Failure(415, 'json_required');
  }
  if (+request.headers.get('Content-Length') > maxBytes) throw new Failure(413, 'too_large');
  if (!request.body) throw new Failure(400, 'invalid_body');

  // Content-Length is absent on some streamed requests.
  const decoder = new TextDecoder('utf-8', { fatal: true });
  let size = 0;
  let text = '';
  try {
    for await (const chunk of request.body) {
      size += chunk.byteLength;
      if (size > maxBytes) throw new Failure(413, 'too_large');
      text += decoder.decode(chunk, { stream: true });
    }
    const body = JSON.parse(text + decoder.decode());
    if (body && typeof body === 'object' && !Array.isArray(body)) return body;
  } catch (error) {
    if (error instanceof Failure) throw error;
  }
  throw new Failure(400, 'invalid_body');
}

function validate(method, body, now) {
  const { box, salt, expiresAt, revision } = body;
  const fields = {
    POST: ['box', 'salt', 'expiresAt', 'revision'],
    PUT: ['box', 'revision'],
    PATCH: ['expiresAt'],
  }[method];
  if (Object.keys(body).some(k => !fields.includes(k))) throw new Failure(400, 'unexpected_field');
  if (method !== 'PATCH') {
    if (typeof box !== 'string' || box.length < 39 || box.length % 4 === 1 ||
        /[^A-Za-z0-9_-]/.test(box)) throw new Failure(400, 'invalid_box');
    if (!Number.isSafeInteger(revision) || revision < 1) throw new Failure(400, 'invalid_revision');
  }
  if (method === 'POST' && salt !== '' && (typeof salt !== 'string' || !saltPattern.test(salt))) {
    throw new Failure(400, 'invalid_salt');
  }
  if (method !== 'PUT' && expiresAt !== 0 &&
      (!Number.isSafeInteger(expiresAt) || expiresAt <= now || expiresAt > 8640000000000000)) {
    throw new Failure(400, 'invalid_expiry');
  }
}

async function handle(request, env, id) {
  const { method } = request;
  const ip = request.headers.get('CF-Connecting-IP') || 'unknown';
  const limiter = method === 'POST' ? env.CREATES : env.REQUESTS;
  if (!(await limiter.limit({ key: ip })).success) throw new Failure(429, 'rate_limited');

  const key = await digest(id);
  const db = env.DB;
  if (method === 'GET') {
    const row = await db.prepare(
      'SELECT box, salt, expires_at AS expiresAt, updated_at AS updatedAt, revision FROM shares ' +
      'WHERE id_hash=? AND ' + live
    ).bind(key, Date.now()).first();
    if (!row) throw new Failure(404, 'unavailable');
    return row;
  }

  const token = tokenPattern.exec(request.headers.get('Authorization') ?? '')?.[1];
  if (!token) throw new Failure(401, 'token_required');
  const owner = await digest(token);
  const body = method === 'DELETE' ? null : await readBody(request);
  const now = Date.now();
  if (body) validate(method, body, now);

  // All guards must be in the mutation itself. A stale update racing a
  // revocation, or two updates arriving out of order, cannot republish data.
  const where = ' WHERE id_hash=? AND owner_hash=? AND ' + live;
  let statement;
  switch (method) {
    case 'POST':
      statement = db.prepare(
        'INSERT INTO shares (id_hash, owner_hash, box, salt, expires_at, revision, updated_at) ' +
        'VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id_hash) DO NOTHING'
      ).bind(key, owner, body.box, body.salt, body.expiresAt, body.revision, now);
      break;
    case 'PUT':
      statement = db.prepare('UPDATE shares SET box=?, revision=?, updated_at=?' + where + ' AND revision < ?')
        .bind(body.box, body.revision, now, key, owner, now, body.revision);
      break;
    case 'PATCH':
      statement = db.prepare('UPDATE shares SET expires_at=?' + where)
        .bind(body.expiresAt, key, owner, now);
      break;
    case 'DELETE':
      statement = db.prepare('UPDATE shares SET ' + clear + where).bind(key, owner, now);
      break;
  }
  const result = await statement.run();
  if (result.meta.changes) return { ok: true };

  const current = await db.prepare(
    'SELECT revision, owner_hash=? AS authorized FROM shares WHERE id_hash=? AND ' + live
  ).bind(owner, key, Date.now()).first();
  if (!current) throw new Failure(410, 'unavailable');
  if (!current.authorized) throw new Failure(403, 'forbidden');
  throw new Failure(409, 'revision_conflict', { revision: current.revision });
}

export default {
  async fetch(request, env) {
    const headers = new Headers({
      'Cache-Control': 'private, no-store',
      'X-Content-Type-Options': 'nosniff',
      'Referrer-Policy': 'no-referrer',
      'Vary': 'Origin',
    });
    try {
      const origin = request.headers.get('Origin');
      if (origin) {
        const allowed = env.ALLOWED_ORIGINS.split(',').map(value => value.trim());
        if (!allowed.includes(origin)) throw new Failure(403, 'origin_denied');
        headers.set('Access-Control-Allow-Origin', origin);
      }
      const url = new URL(request.url);
      const id = idPattern.exec(url.pathname)?.[1];
      if (!id || url.search) throw new Failure(404, 'not_found');
      if (request.method === 'OPTIONS') {
        headers.set('Access-Control-Allow-Methods', methods.join(', '));
        headers.set('Access-Control-Allow-Headers', 'Authorization, Content-Type');
        return new Response(null, { headers, status: 204 });
      }
      if (!methods.includes(request.method)) throw new Failure(405, 'method_denied');
      const response = await handle(request, env, id);
      return Response.json(response, { headers, status: request.method === 'POST' ? 201 : 200 });
    } catch (error) {
      // Do not expose D1 errors, request details or management credentials.
      const failure = error instanceof Failure ? error : new Failure(503, 'service_unavailable');
      if (failure.status === 429 || failure.status === 503) headers.set('Retry-After', '60');
      return Response.json(failure.body, { headers, status: failure.status });
    }
  },

  async scheduled(_event, env) {
    // The access check is independent of cleanup. Bound work per cron run.
    await env.DB.prepare(
      'UPDATE shares SET ' + clear + ' WHERE id_hash IN (' +
      'SELECT id_hash FROM shares WHERE expires_at > 0 AND expires_at <= ? ORDER BY expires_at LIMIT 100)'
    ).bind(Date.now()).run();
  },
};
