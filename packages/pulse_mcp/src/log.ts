// stderr-only logging (stdout belongs to the stdio MCP transport).
const level = (process.env.PULSEBOX_LOG ?? 'info').toLowerCase();
const order = ['debug', 'info', 'warn', 'error', 'silent'];
const on = (l: string) => order.indexOf(l) >= order.indexOf(level);
const out = (l: string, msg: string) => { if (on(l)) process.stderr.write(`[pulsebox-mcp] ${l}: ${msg}\n`); };
export const log = {
  debug: (m: string) => out('debug', m),
  info: (m: string) => out('info', m),
  warn: (m: string) => out('warn', m),
  error: (m: string) => out('error', m),
};
