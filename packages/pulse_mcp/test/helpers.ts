import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';
import { engineInfo } from '../src/engine/wasm.js';

export const PKG = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
export const ENTRY = path.join(PKG, 'dist/index.js');
export const REPO = path.resolve(PKG, '../..');

/** Engine availability, also re-checked against the package copy of the wasm. */
export function engineAvailable(): { ok: boolean; reason?: string } {
  process.env.PULSEBOX_WASM ??= path.join(PKG, 'wasm/pulse_engine.wasm');
  const i = engineInfo();
  return { ok: i.available, reason: i.reason };
}

export function tmpWorkspace(prefix = 'pbws-'): string {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

export interface Session { client: Client; workspace: string; close: () => Promise<void>; stderr: string[] }

export async function startStdio(env: Record<string, string> = {}): Promise<Session> {
  const workspace = env.PULSEBOX_STUDIO ?? env.PULSEBOX_WORKSPACE ?? tmpWorkspace();
  const transport = new StdioClientTransport({
    command: process.execPath, args: [ENTRY],
    env: { ...(process.env as Record<string, string>), PULSEBOX_LINK: '0', PULSEBOX_LOG: 'warn', ...env, PULSEBOX_STUDIO: workspace, PULSEBOX_WORKSPACE: workspace },
    stderr: 'pipe',
  });
  const stderr: string[] = [];
  transport.stderr?.on('data', (d: Buffer) => stderr.push(String(d)));
  const client = new Client({ name: 'pulsebox-test', version: '1.0.0' });
  await client.connect(transport);
  return { client, workspace, stderr, close: () => client.close() };
}

export interface CallResult { text: string; data: any; isError: boolean; raw: any }

export async function call(client: Client, name: string, args: Record<string, unknown> = {}): Promise<CallResult> {
  const r: any = await client.callTool({ name, arguments: args });
  const text = (r.content ?? []).filter((c: any) => c.type === 'text').map((c: any) => c.text).join('\n');
  return { text, data: r.structuredContent, isError: !!r.isError, raw: r };
}

export async function ok(client: Client, name: string, args: Record<string, unknown> = {}): Promise<CallResult> {
  const r = await call(client, name, args);
  if (r.isError) throw new Error(`${name} failed: ${r.text}`);
  return r;
}
