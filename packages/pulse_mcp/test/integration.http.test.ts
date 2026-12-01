// Streamable HTTP transport with the SDK v2 client: tools work, Origin is
// validated (DNS-rebinding protection), optional bearer token is enforced.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { spawn, type ChildProcess } from 'node:child_process';
import { Client, StreamableHTTPClientTransport } from '@modelcontextprotocol/client';
import { ENTRY, tmpWorkspace } from './helpers.js';

const PORT = 47960 + Math.floor(Math.random() * 30);
const URL_ = `http://127.0.0.1:${PORT}/mcp`;
let proc: ChildProcess;

before(async () => {
  proc = spawn(process.execPath, [ENTRY, '--http', '--port', String(PORT)], {
    env: { ...process.env, PULSEBOX_STUDIO: '', PULSEBOX_WORKSPACE: tmpWorkspace(), PULSEBOX_LINK: '0', PULSEBOX_MCP_TOKEN: 'tok123', PULSEBOX_LOG: 'info' },
    stdio: ['ignore', 'ignore', 'pipe'],
  });
  await new Promise<void>((res, rej) => {
    const t = setTimeout(() => rej(new Error('http server did not start')), 8000);
    proc.stderr!.on('data', (d) => { if (/Streamable HTTP on/.test(String(d))) { clearTimeout(t); res(); } });
  });
});
after(() => { proc?.kill(); });

test('SDK client over Streamable HTTP with bearer token', async () => {
  const client = new Client({ name: 'http-test', version: '1' });
  await client.connect(new StreamableHTTPClientTransport(new URL(URL_), { requestInit: { headers: { authorization: 'Bearer tok123' } } }));
  const { tools } = await client.listTools();
  assert.ok(tools.length >= 22);
  const r: any = await client.callTool({ name: 'pulsebox_status', arguments: {} });
  assert.equal(r.structuredContent.mode, 'headless');
  const w: any = await client.callTool({ name: 'write_steps', arguments: { part: 'kick', grid: 'x...' } });
  assert.ok(!w.isError);
  const g: any = await client.callTool({ name: 'get_pattern', arguments: {} });
  assert.match(g.structuredContent.parts[0].grid, /^x\.\.\.x/);
  await client.close();
});

test('missing/wrong token -> 401; foreign Origin -> 403; wrong path -> 404', async () => {
  const body = JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'tools/list', params: {} });
  const h = { 'content-type': 'application/json', accept: 'application/json, text/event-stream' };
  assert.equal((await fetch(URL_, { method: 'POST', headers: h, body })).status, 401);
  assert.equal((await fetch(URL_, { method: 'POST', headers: { ...h, authorization: 'Bearer nope' }, body })).status, 401);
  assert.equal((await fetch(URL_, { method: 'POST', headers: { ...h, authorization: 'Bearer tok123', origin: 'http://evil.example' }, body })).status, 403);
  assert.equal((await fetch(URL_.replace('/mcp', '/other'), { method: 'POST', headers: { ...h, authorization: 'Bearer tok123' }, body })).status, 404);
  const client = new Client({ name: 'no-token', version: '1' });
  await assert.rejects(client.connect(new StreamableHTTPClientTransport(new URL(URL_))));
});
