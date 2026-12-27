// Optional end-to-end check against a disposable local server and fresh Chrome profile.
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { localServer } from './dev.mjs';
import { client } from './test/support.mjs';

const { chromium } = await import(process.env.PLAYWRIGHT_CORE || 'playwright-core');
const browser = await chromium.launch({ channel: 'chrome' });
const server = localServer().listen(0, '127.0.0.1');
await once(server, 'listening');
const origin = 'http://127.0.0.1:' + server.address().port;
const errors = [];
try {
  for (const locked of [false, true]) {
    const c = client();
    const password = locked ? '示例 pass' : '';
    const page = await browser.newPage({
      viewport: { width: locked ? 360 : 1200, height: 860 },
      locale: locked ? 'zh-CN' : 'en-GB',
      colorScheme: locked ? 'dark' : 'light',
    });
    page.setDefaultTimeout(5000);
    page.on('pageerror', error => errors.push(error.message));
    page.on('request', req => {
      if (req.method() !== 'GET' || !req.url().startsWith(origin + '/') ||
          req.url().split('#')[0].includes(c.key) || req.headers().authorization) errors.push('Unexpected request');
    });
    const document = {
      lang: 'en', title: 'Planning the next workshop', tldr: 'The group chose a Friday afternoon session.',
      points: [{ text: 'Registration opens on Monday.', ref: '03:11' }],
      decisions: [{ text: 'Use the smaller room.', ref: '10:30' }],
      actions: [
        { text: 'Confirm the room booking', owner: 'Alex', due: '09/01', done: true },
        { text: 'Order supplies', owner: 'Sam', due: '', done: false },
      ],
      openQuestions: ['How many people will join online?'],
      labels: { points: 'Highlights' },
    };
    const send = (method, body) => fetch(c.request(method, body, { origin }));
    const create = await send('POST', {
      box: c.seal(document, password), salt: locked ? c.salt : '', revision: 1, expiresAt: Date.now() + 86400000,
    });
    assert.equal(create.status, 201);
    await page.goto(origin + (locked ? '/share' : '/share/') + c.hash);
    if (locked) {
      await page.getByText('请输入访问密码').waitFor();
      assert.equal(await page.locator('article').textContent(), '');
      await page.fill('#password', 'wrong');
      await page.click('#open');
      await page.getByText('请检查访问密码和链接是否正确。').waitFor();
      await page.fill('#password', password);
      await page.click('#open');
    }
    await page.getByRole('heading', { name: document.title }).waitFor();
    await page.getByRole('heading', { name: 'Highlights' }).waitFor();
    assert.equal(await page.locator('.done').count(), 1);
    assert.equal(await page.locator('.ref').count(), 2);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
    if (process.env.SCREENSHOTS) {
      await page.screenshot({ path: process.env.SCREENSHOTS + (locked ? '/mobile.png' : '/desktop.png'), fullPage: true });
    }
    if (!locked) {
      const updated = { ...document, title: '<img src=x onerror=alert(1)>' };
      assert.equal((await send('PUT', { box: c.seal(updated), revision: 2 })).status, 200);
      await page.reload();
      await page.getByText(updated.title).waitFor();
      assert.equal(await page.locator('img').count(), 0);
    }
    const edited = {
      lang: 'en', title: 'Edited workshop',
      blocks: [
        { kind: 'heading', text: 'Edited workshop', level: 1 },
        { kind: 'quote', text: 'Personal note (#2 12:35) · **Verify**' },
        { kind: 'list', marker: '1.', text: 'Confirm the `day`' },
        { kind: 'code', text: '- [ ] literal' },
        { kind: 'task', text: 'Book the room', owner: 'Sam', due: 'Friday', done: true },
        { kind: 'text', text: '<img src=x onerror=alert(1)> ![test](https://example.invalid/x)' },
      ],
    };
    assert.equal((await send('PUT', { box: c.seal(edited, password), revision: 3 })).status, 200);
    await page.reload();
    if (locked) {
      await page.fill('#password', password);
      await page.click('#open');
    }
    await page.getByRole('heading', { name: edited.title }).waitFor();
    assert.equal(await page.locator('article h1').count(), 1);
    assert.equal(await page.locator('blockquote strong').textContent(), 'Verify');
    assert.match(await page.locator('blockquote').textContent(), /Personal note \(#2 12:35\)/);
    assert.equal(await page.locator('article code').textContent(), 'day');
    assert.equal(await page.locator('article pre').textContent(), '- [ ] literal');
    assert.equal(await page.locator('.actions li').count(), 1);
    assert.equal(await page.locator('.actions small').textContent(), 'Sam · Friday');
    assert.equal(await page.locator('.done').count(), 1);
    assert.equal(await page.locator('article img, article a').count(), 0);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
    assert.equal((await send('DELETE')).status, 200);
    await page.reload();
    await page.getByText(locked ? '无法打开总结' : 'Summary unavailable').waitFor();
    assert.equal(await page.locator('article').textContent(), '');
    await page.close();
  }
  assert.deepEqual(errors, []);
  console.log('Reader smoke tests passed.');
} finally {
  await browser.close();
  server.close();
}
