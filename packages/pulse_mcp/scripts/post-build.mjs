// Copies non-TS assets (the composition guide) next to the compiled output and
// marks the CLI entry executable.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const pkg = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
fs.mkdirSync(path.join(pkg, 'dist/mcp'), { recursive: true });
fs.copyFileSync(path.join(pkg, 'src/mcp/guide.md'), path.join(pkg, 'dist/mcp/guide.md'));
try { fs.chmodSync(path.join(pkg, 'dist/index.js'), 0o755); } catch { /* windows */ }
