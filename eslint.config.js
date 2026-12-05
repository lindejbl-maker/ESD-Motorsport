import js from '@eslint/js';
import globals from 'globals';

export default [
  {
    ignores: [
      'node_modules/',
      'coverage/',
      'playwright-report/',
      'test-results/',
      '.stryker-tmp/',
      'reports/',
      '.claude/',
      '.firebase-public/',
    ],
  },
  js.configs.recommended,
  {
    // The site script runs in the browser as a classic script.
    files: ['script.js'],
    languageOptions: { sourceType: 'script', globals: { ...globals.browser } },
    rules: {
      // script.js declares `const status` (the booking form's status line), which shadows window.status.
      // That is legal for a global const and works in every browser; the rule would only force an edit to live site code.
      'no-redeclare': ['error', { builtinGlobals: false }],
    },
  },
  {
    // Config files and tests run in Node (tests also use the DOM that jsdom provides).
    files: ['*.config.js', 'tests/**/*.js', 'e2e/**/*.js'],
    languageOptions: { sourceType: 'module', globals: { ...globals.node, ...globals.browser } },
  },
];
