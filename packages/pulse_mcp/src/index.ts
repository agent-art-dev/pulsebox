#!/usr/bin/env node
// pulsebox-mcp — MCP server for the Pulsebox groovebox.
//   node dist/index.js            stdio (Claude Code, Claude Desktop, …)
//   node dist/index.js --http     Streamable HTTP on http://127.0.0.1:47801/mcp
// Options: --port <n> (HTTP), --workspace <dir>, --no-link (disable the PCP live link).
// Env: PULSEBOX_STUDIO (workspace root, default ~/Music/PulseboxStudio; PULSEBOX_WORKSPACE = alias), PULSEBOX_WASM, PULSEBOX_MCP_TOKEN (HTTP bearer),
//      PULSEBOX_LINK (0 = off), PULSEBOX_LINK_PORT, PULSEBOX_LINK_TOKEN, PULSEBOX_LOG.
// Logging goes to stderr only.

import { createServer, type IncomingMessage, type ServerResponse } from 'node:http';
import crypto from 'node:crypto';
import { createMcpHandler } from '@modelcontextprotocol/server';
import { serveStdio } from '@modelcontextprotocol/server/stdio';
import { toNodeHandler, localhostHostValidation, localhostOriginValidation } from '@modelcontextprotocol/node';
import { PulseContext, SERVER_VERSION } from './context.js';
import { createServerFactory } from './mcp/server.js';
import { log } from './log.js';

interface Args { http: boolean; port: number; host: string; workspace?: string; link: boolean }

function parseArgs(argv: string[]): Args {
  const a: Args = { http: false, port: Number(process.env.PULSEBOX_MCP_PORT) || 47801, host: '127.0.0.1', link: true };
  for (let i = 0; i < argv.length; i++) {
    const v = argv[i];
    if (v === '--http') a.http = true;
    else if (v === '--port') a.port = Number(argv[++i]);
    else if (v === '--workspace') a.workspace = argv[++i];
    else if (v === '--no-link') a.link = false;
    else if (v === '--help' || v === '-h') {
      process.stderr.write('pulsebox-mcp [--http [--port 47801]] [--workspace DIR] [--no-link]\n');
      process.exit(0);
    } else if (v === '--version') { process.stderr.write(`${SERVER_VERSION}\n`); process.exit(0); }
  }
  return a;
}

function bearerOk(req: IncomingMessage, token: string): boolean {
  const h = req.headers.authorization ?? '';
  const m = /^Bearer\s+(.+)$/i.exec(h);
  if (!m) return false;
  const a = Buffer.from(m[1]), b = Buffer.from(token);
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

export async function startHttp(ctx: PulseContext, port: number, host = '127.0.0.1', token = process.env.PULSEBOX_MCP_TOKEN) {
  const handler = createMcpHandler(createServerFactory(ctx), { onerror: (e) => log.warn(`http: ${e.message}`) });
  const node = toNodeHandler(handler);
  const validateHost = localhostHostValidation();
  const validateOrigin = localhostOriginValidation();
  const srv = createServer((req: IncomingMessage, res: ServerResponse) => {
    const url = new URL(req.url ?? '/', 'http://localhost');
    if (!validateHost(req, res) || !validateOrigin(req, res)) return;
    if (url.pathname !== '/mcp') { res.writeHead(404, { 'content-type': 'text/plain' }).end('not found (MCP endpoint is /mcp)'); return; }
    if (token && !bearerOk(req, token)) {
      res.writeHead(401, { 'content-type': 'application/json', 'www-authenticate': 'Bearer realm="pulsebox-mcp"' }).end(JSON.stringify({ error: 'unauthorized' }));
      return;
    }
    Promise.resolve(node(req, res)).catch((e: Error) => { log.error(`http handler: ${e.message}`); if (!res.headersSent) res.writeHead(500).end(); });
  });
  await new Promise<void>((resolve, reject) => { srv.once('error', reject); srv.listen(port, host, () => resolve()); });
  log.info(`Streamable HTTP on http://${host}:${port}/mcp${token ? ' (bearer token required)' : ''}`);
  return { server: srv, close: async () => { await handler.close?.(); await new Promise<void>((r) => srv.close(() => r())); } };
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const ctx = new PulseContext({ workspace: args.workspace, enableLink: args.link ? undefined : false });
  await ctx.start();
  const eng = ctx.engine();
  log.info(`workspace ${ctx.ws.root}; engine ${eng.available ? `ABI ${eng.abi}` : `unavailable (${eng.reason})`}`);
  const shutdown = async () => { await ctx.close(); process.exit(0); };
  process.on('SIGINT', shutdown);
  process.on('SIGTERM', shutdown);
  if (args.http) {
    await startHttp(ctx, args.port, args.host);
  } else {
    serveStdio(createServerFactory(ctx), { onerror: (e) => log.warn(`stdio: ${e.message}`) });
    process.stdin.on('end', () => { void shutdown(); });
  }
}

main().catch((e) => { log.error((e as Error).stack ?? String(e)); process.exit(1); });
