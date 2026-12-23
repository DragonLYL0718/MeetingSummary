// A disposable same-origin fixture for tests with synthetic meetings only.
// Node 22.13+ provides SQLite, Web Crypto and the fetch request/response APIs.
import { DatabaseSync } from 'node:sqlite';
import { createServer } from 'node:http';
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import worker from './worker.mjs';

function limiter(max) {
  let minute = -1;
  let calls = 0;
  return {
    async limit() {
      const now = Math.floor(Date.now() / 60000);
      if (now !== minute) {
        minute = now;
        calls = 0;
      }
      return { success: ++calls <= max };
    },
  };
}

export function fixture() {
  const sqlite = new DatabaseSync(':memory:');
  sqlite.exec(readFileSync(new URL('migrations/0001_shares.sql', import.meta.url), 'utf8'));
  const DB = {
    prepare(sql) {
      const statement = sqlite.prepare(sql);
      return {
        bind(...params) {
          return {
            async run() { return { meta: statement.run(...params) }; },
            async first() { return statement.get(...params) ?? null; },
          };
        },
      };
    },
  };
  const env = { DB, CREATES: limiter(10), REQUESTS: limiter(120), ALLOWED_ORIGINS: 'https://meeting.rayleigh-lin.top' };
  return { env, sqlite };
}

const files = {
  '/share': ['index.html', 'text/html'],
  '/share/': ['index.html', 'text/html'],
  '/share/index.html': ['index.html', 'text/html'],
  '/share/reader.js': ['reader.js', 'text/javascript'],
  '/share/crypto.mjs': ['crypto.mjs', 'text/javascript'],
  '/share/reader.css': ['reader.css', 'text/css'],
};

export function localServer() {
  const { env, sqlite } = fixture();
  const server = createServer(async (req, res) => {
    try {
      const url = new URL(req.url, 'http://127.0.0.1');
      if (Object.hasOwn(files, url.pathname)) {
        const [path, type] = files[url.pathname];
        const data = readFileSync(new URL('../app/web/share/' + path, import.meta.url));
        res.writeHead(200, { 'Content-Type': type + '; charset=utf-8', 'Cache-Control': 'no-store' });
        res.end(data);
        return;
      }
      const origin = req.headers.origin;
      const local = origin && /^http:\/\/(127\.0\.0\.1|localhost):\d+$/.test(origin);
      const request = new Request(url, {
        method: req.method,
        headers: req.headers,
        body: ['GET', 'HEAD'].includes(req.method) ? null : req,
        duplex: 'half',
      });
      const response = await worker.fetch(request, local ? { ...env, ALLOWED_ORIGINS: origin } : env);
      res.writeHead(response.status, Object.fromEntries(response.headers));
      res.end(Buffer.from(await response.arrayBuffer()));
    } catch {
      res.writeHead(500).end();
    }
  });
  server.on('close', () => sqlite.close());
  return server;
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const port = Number(process.env.PORT || 8787);
  localServer().listen(port, '127.0.0.1', () => {
    console.log('Local in-memory API and reader at http://127.0.0.1:' + port);
  });
}
