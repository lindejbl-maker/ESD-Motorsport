// The published security.txt (RFC 9116) and the build lists that ship it.
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

// The mutation run executes tests inside an ignored sandbox that lacks scripts/, so read from the repository root.
const ROOT = execFileSync('git', ['rev-parse', '--show-toplevel'], { encoding: 'utf8' }).trim();
const read = (path) => readFileSync(resolve(ROOT, path), 'utf8');
const fields = read('.well-known/security.txt')
  .split(/\r?\n/)
  .filter((line) => line && !line.startsWith('#'))
  .map((line) => line.split(/: (.*)/).slice(0, 2));
const values = (name) => fields.filter(([key]) => key === name).map(([, value]) => value);

describe('security.txt', () => {
  it('names the role mailbox and its canonical address', () => {
    expect(values('Contact')).toEqual(['mailto:security@esdmotorsport.com']);
    expect(values('Canonical')).toEqual(['https://esdmotorsport.com/.well-known/security.txt']);
  });

  it('has one Expires date, more than 30 days and at most a year ahead (renew it when this fails)', () => {
    const expires = values('Expires');
    expect(expires).toHaveLength(1);
    const days = (Date.parse(expires[0]) - Date.now()) / 86_400_000;
    expect(days).toBeGreaterThan(30);
    expect(days).toBeLessThanOrEqual(366);
  });

  it('is the only tracked or new file in .well-known, because the whole folder is published', () => {
    const files = execFileSync('git', ['ls-files', '--cached', '--others', '--exclude-standard', '--', '.well-known'], {
      cwd: ROOT,
      encoding: 'utf8',
    });
    expect(files.trim().split('\n')).toEqual(['.well-known/security.txt']);
  });

  it('keeps the hosting ignore list that was checked to upload it', () => {
    // Checked with the firebase-tools 15.38.1 file lister (docs/security/security-txt.md). Re-check before changing this.
    expect(JSON.parse(read('firebase.json')).hosting.ignore).toEqual(['firebase.json', '**/.*', '**/node_modules/**']);
  });

  it('is in the hosting build list, the docker allow-list and both images', () => {
    expect(read('.dockerignore')).toMatch(/^!\.well-known\/$/m);
    expect(read('scripts/build-hosting-dir.sh')).toMatch(/^DIRS="assets \.well-known"$/m);
    for (const path of ['deploy/Dockerfile', 'test-env/Dockerfile']) {
      expect(read(path)).toContain('COPY .well-known/security.txt /usr/share/nginx/html/.well-known/security.txt');
    }
  });

  it('is served as UTF-8 by both nginx configs, as RFC 9116 requires', () => {
    for (const path of ['test-env/nginx.conf', 'deploy/nginx.conf']) {
      expect(read(path)).toMatch(/^\s*charset utf-8;$/m);
    }
  });
});
