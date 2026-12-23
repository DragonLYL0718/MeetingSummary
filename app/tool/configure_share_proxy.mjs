import { writeFileSync } from 'node:fs';

// Only the generated site needs a rewrite. Keep deployment-specific values
// out of the source tree and never embed a Cloudflare credential in the app.
const origin = process.env.SHARE_WORKER_ORIGIN;
const rewrites = [];
if (origin) {
  const url = new URL(origin);
  if (url.origin !== origin || url.protocol !== 'https:' || url.port || !url.hostname.includes('.')) {
    throw new Error('SHARE_WORKER_ORIGIN must be an HTTPS origin without a path, port or trailing slash.');
  }
  const source = '/api/shares/:id';
  rewrites.push({ source, destination: origin + source });
} else {
  console.warn('SHARE_WORKER_ORIGIN is unset. The generated site will have no share API proxy.');
}
// Prevent a deployment from retaining the previous proxy when the variable is removed.
writeFileSync('build/web/vercel.json', JSON.stringify({
  rewrites,
  headers: [{
    source: '/share/:path*',
    headers: [
      { key: 'Referrer-Policy', value: 'no-referrer' },
      { key: 'X-Content-Type-Options', value: 'nosniff' },
      { key: 'Content-Security-Policy', value: "frame-ancestors 'none'" },
    ],
  }],
}, null, 2) + '\n');
