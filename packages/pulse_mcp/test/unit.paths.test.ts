import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { Workspace, PathSafetyError } from '../src/backends/workspace.js';
import { isAllowedOrigin } from '../src/backends/live.js';

test('workspace path safety', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'pbws-'));
  const ws = new Workspace(root);
  assert.equal(ws.resolve('exports/a.pulse'), path.join(ws.root, 'exports/a.pulse'));
  assert.equal(ws.resolve('./a/../b.pulse'), path.join(ws.root, 'b.pulse'));
  for (const bad of ['../x.pulse', 'a/../../x.pulse', '/etc/passwd', '~/x.pulse', 'C:\\x.pulse', 'a\0b', '', '..']) {
    assert.throws(() => ws.resolve(bad), PathSafetyError, bad);
  }
  assert.throws(() => ws.resolve('a.txt', { ext: ['.pulse'] }), PathSafetyError);
  // symlink escape
  const outside = fs.mkdtempSync(path.join(os.tmpdir(), 'pbout-'));
  fs.symlinkSync(outside, path.join(ws.root, 'link'));
  assert.throws(() => ws.resolve('link/x.pulse'), PathSafetyError);
  // atomic write leaves no temp files
  ws.writeAtomic(path.join(ws.root, 'f.json'), '{}');
  assert.deepEqual(fs.readdirSync(ws.root).filter((f) => f.endsWith('.tmp')), []);
});

test('PCP origin policy', () => {
  assert.ok(isAllowedOrigin(undefined));
  assert.ok(isAllowedOrigin('http://localhost:8080'));
  assert.ok(isAllowedOrigin('https://127.0.0.1:5000'));
  assert.ok(!isAllowedOrigin('http://evil.com'));
  assert.ok(!isAllowedOrigin('http://localhost.evil.com'));
  assert.ok(!isAllowedOrigin('file://'));
  assert.ok(!isAllowedOrigin('null'));
});
