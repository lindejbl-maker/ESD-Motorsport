import { defineConfig, devices } from '@playwright/test';

const PORT = 4173;

export default defineConfig({
  testDir: 'e2e',
  fullyParallel: true,
  // A stray test.only would silently shrink this gate.
  forbidOnly: true,
  // Two workers: the page carries ~6 MB of photos, and more parallel browsers made timings flaky on a laptop.
  workers: 2,
  expect: { timeout: 10_000 },
  reporter: [['list']],
  use: { baseURL: `http://127.0.0.1:${PORT}` },
  // Serves the static site from the project root with Python's built-in server (no extra dependency).
  webServer: {
    command: `python3 -m http.server ${PORT} --bind 127.0.0.1`,
    url: `http://127.0.0.1:${PORT}/index.html`,
    // Never test someone else's server: if the port is busy, fail loudly instead.
    reuseExistingServer: false,
  },
  projects: [
    { name: 'desktop', testIgnore: /mobile\.spec\.js/, use: { ...devices['Desktop Chrome'], viewport: { width: 1280, height: 800 } } },
    { name: 'mobile', use: { ...devices['Pixel 5'] } },
  ],
});
