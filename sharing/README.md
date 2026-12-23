# Encrypted summary sharing

MeetingSummary publishes one encrypted language copy per link. The [reader](../app/web/share/) is a standalone static page. It never opens the Flutter library. A Cloudflare Worker handles access to D1. The Worker and reader need no Gemini key, Firebase credentials, recordings or transcripts.

## Local verification

Use Node 22.13 or newer with the built-in SQLite module. From the repository root, run these commands separately.

```sh
node --test sharing/test/*.test.mjs
node sharing/dev.mjs
```

The development server binds to `127.0.0.1:8787` by default. It uses the production Worker functions with a disposable SQLite database and local rate counters. Set `PORT` to change the port. Use synthetic meetings only. The database disappears when the process stops.

To connect a local Flutter client, run the following from `app/`.

```sh
flutter run -d chrome --dart-define=SHARE_ORIGIN=http://127.0.0.1:8787
```

For the optional reader smoke test, install Chrome and `playwright-core` in the test environment. From the repository root run `node sharing/browser-smoke.mjs`. You can point `PLAYWRIGHT_CORE` at an external installation's `index.mjs`. This test starts its own loopback server. It checks the password prompt, a wrong password, rendered text, markup escaping, mobile and desktop layouts, updates and revocation.

## Set up the hosted service

Use a [Workers Free](https://www.cloudflare.com/products/workers/) account and [D1 Free](https://developers.cloudflare.com/d1/platform/pricing/). Leave paid plans, billing and add-ons disabled. If setup asks for payment information, stop and check the selected plan. Only the service operator needs a Cloudflare account.

1. Run the following commands in `sharing/`. The first command opens the Wrangler sign-in flow. Choose a database location appropriate for your organization before creating it. See [D1 data location](https://developers.cloudflare.com/d1/configuration/data-location/) for available options.

   ```sh
   cp wrangler.toml wrangler.local.toml
   npx wrangler@4 login
   npx wrangler@4 d1 create meeting-summary-shares --config wrangler.local.toml
   ```

2. In the ignored `wrangler.local.toml` set `database_id` to the returned UUID. Set `ALLOWED_ORIGINS` to the public HTTPS website origin, such as `https://meeting.rayleigh-lin.top`. For several trusted sites use a comma-separated list with no trailing slashes. Ensure both [rate limit namespaces](https://developers.cloudflare.com/workers/runtime-apis/bindings/rate-limit/) are unique to this service in your account.

3. Verify local migration and bundling. The development command starts a loopback Worker without the static reader. Stop it after testing. Use Wrangler 4.36 or newer.

   ```sh
   npx wrangler@4 d1 migrations apply meeting-summary-shares --local --config wrangler.local.toml
   npx wrangler@4 deploy --dry-run --config wrangler.local.toml
   npx wrangler@4 dev --local --config wrangler.local.toml
   ```

4. Apply the migration to the new D1 database and deploy. Verify that Wrangler shows the expected account and database before confirming the remote operation. Keep account credentials and local configuration outside Git.

   ```sh
   npx wrangler@4 d1 migrations apply meeting-summary-shares --remote --config wrangler.local.toml
   npx wrangler@4 deploy --config wrangler.local.toml
   ```

5. Set the GitHub Actions repository variable `SHARE_WORKER_ORIGIN` to the HTTPS Worker origin returned by the deployment, without a trailing slash. The web build uses the variable to generate a Vercel rewrite from `/api/shares/:id` to the same path on the Worker. Publish the website through the normal workflow. Keep manual changes out of `web-dist`. For other hosting providers, configure an equivalent reverse proxy that preserves the method, body, `Authorization` header and response status and respects `Cache-Control: no-store`.

6. For a custom site, build Flutter with `--dart-define=SHARE_ORIGIN=https://your-site.example` using its actual origin. The reader expects a same-origin API. If serving the API directly from a separate hostname, also adjust the reader's `share-api` meta value and `connect-src` policy and allow the website origin on the Worker. The Flutter client still needs an API at its configured origin.

7. Check the public route with a synthetic summary. Open the invitation in a separate browser profile, verify that an incorrect password fails, update the summary and reopen the same URL. Revoke the link and confirm that the reader no longer retrieves content. Do not use production meeting data for smoke tests.

## API and privacy boundaries

All operations use `/api/shares/<id>`. The application generates a random 16-byte id, 32-byte reader key and separate 32-byte management token. Binary fields use unpadded base64url. The reader link uses `/share/#<id>.<reader-key>`. Only the id travels to the API. A protected invitation also requires the password. Anyone who receives the entire invitation, including the password, can read the summary.

| Method | JSON body | Result |
| --- | --- | --- |
| POST | `box`, `salt`, `expiresAt`, `revision` | Creates a new id. Returns 201. |
| GET | None | Returns the encrypted envelope with its revision, update time and expiry. |
| PUT | `box`, `revision` | Publishes only a newer revision. Older or duplicate revisions return 409. |
| PATCH | `expiresAt` | Changes expiry on a live link. |
| DELETE | None | Retires a link. Releases its ciphertext and management hash. |

Writes require the management token as a bearer credential. The Worker stores digests of the id and management token. CORS restricts browsers, while native clients can omit the Origin header. Link creation is open to clients without accounts and subject to rate limits. No endpoint lists shares.

Each box contains a 12-byte random nonce, AES-256-GCM ciphertext and a 16-byte tag. The id string is the authenticated additional data. The reader uses the URL key directly for unprotected invitations. For protected invitations, both clients derive a 32-byte key via PBKDF2-HMAC-SHA256 with 600,000 iterations over the UTF-8 password, using the random 16-byte salt followed by the reader key as the derivation salt. Password verification happens on the receiving device. Use strong passwords and send them separately for sensitive content. Never log complete links, passwords, authorization headers or request bodies.

Times are Unix milliseconds. An expiry of zero means no scheduled expiry. The Worker rejects expired reads and changes independently of the cleanup schedule. A [cron trigger](https://developers.cloudflare.com/workers/configuration/cron-triggers/) clears up to 100 expired envelopes every ten minutes. A digest of each spent id remains to prevent reuse by stale requests. Restrict access to backups. [D1 Free](https://developers.cloudflare.com/d1/platform/limits/) supports a seven-day recovery window. Revocation cannot recall copies already downloaded.

The client caps the plaintext at 380 KiB. After encryption and base64url encoding, a full-size upload is about 507 KiB. The Worker caps each JSON upload at 512 KiB, below [D1's 2 MB row limit](https://developers.cloudflare.com/d1/platform/limits/). D1 [does not charge for data transfer](https://developers.cloudflare.com/workers/platform/pricing/). Requests and responses proxied through Vercel still count toward the site's [CDN usage](https://vercel.com/docs/manage-cdn-usage).

Rate limits are approximate and local to Cloudflare locations. A shared proxy can cause several users to share a counter. Monitor the [Workers limits](https://developers.cloudflare.com/workers/platform/limits/) and D1 storage and row usage. Stop new writes or adjust throttling before storage runs out. A quota failure can delay updates and revocations. Confirm success with the server before reporting that a link has been revoked.
