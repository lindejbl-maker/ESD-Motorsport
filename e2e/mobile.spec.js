// Phone-size only: the menu toggle is hidden at desktop widths, so the desktop project ignores this file (playwright.config.js).
import { expect, test } from '@playwright/test';

test.beforeEach(async ({ page }) => {
  await page.route(/fonts\.(googleapis|gstatic)\.com/, (route) => route.abort());
});

test('mobile menu opens from the toggle and closes after choosing a link', async ({ page }) => {
  await page.goto('/index.html');
  const toggle = page.locator('.nav-toggle');
  await expect(toggle).toBeVisible();
  await expect(toggle).toHaveAttribute('aria-expanded', 'false');

  await toggle.click();
  await expect(toggle).toHaveAttribute('aria-expanded', 'true');
  await expect(page.locator('#nav-links')).toBeVisible();

  await page.locator('#nav-links a').first().click();
  await expect(toggle).toHaveAttribute('aria-expanded', 'false');
});
