import { defineConfig } from 'vitest/config';

export default defineConfig({
  test: {
    environment: 'jsdom',
    include: ['tests/**/*.test.js'],
    coverage: {
      provider: 'v8',
      include: ['script.js'],
      reporter: ['text', 'json-summary'],
      // Coverage floor for the site script. A run below any of these fails (the Kit's coverage check relies on this).
      thresholds: { lines: 95, functions: 95, branches: 98, statements: 95 },
    },
  },
});
