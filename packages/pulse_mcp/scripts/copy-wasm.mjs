// Copies the engine WebAssembly module into this package (wasm/pulse_engine.wasm)
// so the server never reads the app folder at runtime.
// Source: $PULSEBOX_WASM_SRC or <repo>/app/web/pulse/pulse_engine.wasm.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const pkg = path.resolve(here, '..');
const src = process.env.PULSEBOX_WASM_SRC || path.resolve(pkg, '../../app/web/pulse/pulse_engine.wasm');
const dst = path.join(pkg, 'wasm', 'pulse_engine.wasm');
if (!fs.existsSync(src)) {
  console.error(`copy-wasm: source not found (${src}); keeping existing ${fs.existsSync(dst) ? dst : '(none)'}`);
  process.exit(0);
}
fs.mkdirSync(path.dirname(dst), { recursive: true });
fs.copyFileSync(src, dst);
let abi = '?';
try {
  const mod = new WebAssembly.Module(fs.readFileSync(dst));
  const stub = new Proxy({}, { get: () => () => 0 });
  const inst = new WebAssembly.Instance(mod, { wasi_snapshot_preview1: stub });
  abi = inst.exports.pe_abi_version?.();
} catch (e) { abi = `error: ${e.message}`; }
console.error(`copy-wasm: ${path.relative(pkg, dst)} <- ${src} (${fs.statSync(dst).size} bytes, ABI ${abi})`);
