// Smoke tests for the live page in a real browser (desktop and phone sizes, see playwright.config.js).
import { expect, test } from '@playwright/test';

test.beforeEach(async ({ page }) => {
  // Keep the tests independent of the network: Google Fonts is not needed to check behaviour.
  await page.route(/fonts\.(googleapis|gstatic)\.com/, (route) => route.abort());
});

test('loads without script errors and shows the main heading', async ({ page }) => {
  const problems = [];
  const sameOrigin = (url) => url.startsWith('http://127.0.0.1');
  page.on('pageerror', (error) => problems.push(error.message));
  page.on('console', (msg) => {
    // The blocked Google Fonts requests log a generic load error; every other console error counts.
    if (msg.type() === 'error' && !/fonts\.(googleapis|gstatic)\.com/.test(msg.location().url)) problems.push(msg.text());
  });
  page.on('response', (r) => {
    if (sameOrigin(r.url()) && r.status() >= 400) problems.push(`${r.status()} ${r.url()}`);
  });
  page.on('requestfailed', (r) => {
    if (sameOrigin(r.url())) problems.push(`failed ${r.url()}`);
  });

  await page.goto('/index.html');
  await expect(page).toHaveTitle(/ESD Motorsport/);
  await expect(page.locator('h1').first()).toBeVisible();
  await expect(page.locator('html')).toHaveClass(/js/);
  expect(problems).toEqual([]);
});

test('every in-page navigation link points at a section that exists', async ({ page }) => {
  await page.goto('/index.html');
  const hrefs = await page.locator('a[href^="#"]').evaluateAll((links) => links.map((a) => a.getAttribute('href')));
  expect(hrefs.length).toBeGreaterThan(0);
  for (const href of hrefs) {
    if (href === '#') continue;
    await expect(page.locator(href), `target of ${href}`).toHaveCount(1);
  }
});

test('links that open a new tab use rel=noopener', async ({ page }) => {
  await page.goto('/index.html');
  const rels = await page.locator('a[target="_blank"]').evaluateAll((links) => links.map((a) => a.getAttribute('rel') || ''));
  expect(rels.length).toBeGreaterThan(0);
  for (const rel of rels) expect(rel).toContain('noopener');
});

test('all images load', async ({ page }) => {
  await page.goto('/index.html');
  // Load the lazy photos now instead of scrolling to each one. The photo viewer's own <img class="lb-img"> starts
  // empty on purpose (it is filled when a photo is opened), so it is left out.
  await page.evaluate(() => document.querySelectorAll('img[loading="lazy"]').forEach((img) => (img.loading = 'eager')));
  const images = page.locator('img:not(.lb-img)');
  expect(await images.count()).toBeGreaterThan(0);
  await expect
    .poll(
      () =>
        images.evaluateAll((list) => list.filter((img) => !(img.complete && img.naturalWidth > 0)).map((img) => img.getAttribute('src'))),
      {
        message: 'images that did not load',
        timeout: 20_000,
      },
    )
    .toEqual([]);
});

test('photo viewer opens, steps through photos and closes with Escape', async ({ page }) => {
  await page.goto('/index.html');
  const total = await page.locator('.g-open img').count();
  const first = page.locator('.g-open').first();
  await first.scrollIntoViewIfNeeded();
  await first.click();

  const viewer = page.locator('#lightbox');
  await expect(viewer).toBeVisible();
  await expect(page.locator('.lb-count')).toHaveText(`1 / ${total}`);
  await expect(page.locator('body')).toHaveCSS('overflow', 'hidden');
  await page.locator('.lb-next').click();
  await expect(page.locator('.lb-count')).toHaveText(`2 / ${total}`);
  await page.locator('.lb-prev').click();
  await page.locator('.lb-prev').click();
  await expect(page.locator('.lb-count')).toHaveText(`${total} / ${total}`);

  await page.keyboard.press('Escape');
  await expect(viewer).toBeHidden();
  await expect(page.locator('body')).not.toHaveCSS('overflow', 'hidden');
});

test('booking form asks for a name, then opens WhatsApp with the message', async ({ page, context }) => {
  // Never reach WhatsApp from a test: answer its URL ourselves.
  await context.route(/wa\.me/, (route) => route.fulfill({ status: 200, contentType: 'text/html', body: 'ok' }));
  await page.goto('/index.html');
  const form = page.locator('#contact-form');
  await form.scrollIntoViewIfNeeded();

  await form.getByRole('button').click();
  await expect(page.locator('#name-error')).toHaveText('Please enter your name.');
  await expect(form.locator('#name')).toHaveAttribute('aria-invalid', 'true');

  await form.locator('#name').fill('Test Driver');
  await form.locator('#service').selectOption('Data Analysis');
  await form.locator('#message').fill('Running a test');
  const popup = page.waitForEvent('popup');
  await form.getByRole('button').click();
  const opened = await popup;

  const url = new URL(opened.url());
  expect(url.origin).toBe('https://wa.me');
  expect(url.searchParams.get('text')).toContain('my name is Test Driver');
  expect(url.searchParams.get('text')).toContain('Data Analysis');
  expect(url.searchParams.get('text')).toContain('Running a test');
  await expect(page.locator('#name-error')).toHaveCount(0);
  await expect(page.locator('.form-status')).toContainText('WhatsApp is opening');
});

test('the repository copy of security.txt is reachable (not a hosting check)', async ({ request }) => {
  const response = await request.get('/.well-known/security.txt');
  expect(response.status()).toBe(200);
  expect(response.headers()['content-type']).toContain('text/plain');
  expect(await response.text()).toContain('Contact: mailto:security@esdmotorsport.com');
});
