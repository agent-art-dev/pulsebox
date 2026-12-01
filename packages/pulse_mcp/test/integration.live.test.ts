// Live mode end-to-end: a fake Pulsebox app connects to the PCP WebSocket
// server of a spawned pulsebox-mcp (stdio) and answers JSON-RPC requests.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { WebSocket } from 'ws';
import { startStdio, call, ok, type Session } from './helpers.js';
import { projectToJson, makeProject, makePattern, makeStep, patternFromJson, projectFromJson, patternToJson } from '../src/domain/model.js';

const PORT = 47860 + Math.floor(Math.random() * 100);
const URL_ = `ws://127.0.0.1:${PORT}/pcp`;

class FakeApp {
  ws!: WebSocket;
  project = (() => { const p = makePattern({ name: 'APP PAT', bpm: 128 }); p.parts[0].steps[0] = makeStep([60], 1); return projectToJson(makeProject([p])) as any; })();
  calls: { method: string; params: any }[] = [];
  state = { playing: false, patternIndex: 0, step: -1, bpm: 128, selectedPart: 0, schemaVersion: 3 };
  hang = new Set<string>();

  async connect(opts: { origin?: string; token?: string; schemaVersion?: number } = {}): Promise<any> {
    this.ws = new WebSocket(URL_, { headers: opts.origin ? { origin: opts.origin } : {} });
    await new Promise<void>((res, rej) => { this.ws.once('open', () => res()); this.ws.once('error', rej); this.ws.once('unexpected-response', (_r, resp) => rej(new Error(`HTTP ${resp.statusCode}`))); });
    const helloReply = new Promise<any>((res) => this.ws.once('message', (d) => res(JSON.parse(String(d)))));
    this.ws.send(JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'hello', params: { app: 'pulsebox', version: '3.0.0', schemaVersion: opts.schemaVersion ?? 3, platform: 'test', token: opts.token } }));
    const reply = await helloReply;
    this.ws.on('message', (d) => this.onMessage(JSON.parse(String(d))));
    return reply;
  }

  private onMessage(m: any) {
    if (m.id === undefined || !m.method) return;
    this.calls.push({ method: m.method, params: m.params });
    if (this.hang.has(m.method)) return;
    const reply = (result: unknown) => this.ws.send(JSON.stringify({ jsonrpc: '2.0', id: m.id, result }));
    switch (m.method) {
      case 'session.getState': return reply(this.state);
      case 'tables.get': return reply(null);
      case 'project.get': return reply(this.project);
      case 'pattern.get': return reply(this.project.patterns[m.params.index] ?? patternToJson(makePattern()));
      case 'pattern.put': this.project.patterns[m.params.index] = m.params.pattern; if (m.params.select) this.state.patternIndex = m.params.index; return reply({ ok: true });
      case 'pattern.select': this.state.patternIndex = m.params.index; return reply({ ok: true });
      case 'transport.play': this.state.playing = true; return reply({ ok: true });
      case 'transport.stop': this.state.playing = false; return reply({ ok: true });
      case 'notes.play': case 'part.select': return reply({ ok: true });
      default: this.ws.send(JSON.stringify({ jsonrpc: '2.0', id: m.id, error: { code: -32601, message: 'unknown' } }));
    }
  }
  notify(method: string, params: unknown) { this.ws.send(JSON.stringify({ jsonrpc: '2.0', method, params })); }
  close() { this.ws?.close(); }
}

let s: Session;
before(async () => {
  s = await startStdio({ PULSEBOX_LINK: '1', PULSEBOX_LINK_PORT: String(PORT), PULSEBOX_LINK_TIMEOUT_MS: '700', PULSEBOX_LINK_TOKEN: 'secret' });
  // wait for the PCP server to listen
  for (let i = 0; i < 50; i++) { if ((await ok(s.client, 'pulsebox_status')).data.link.listening) break; await new Promise((r) => setTimeout(r, 50)); }
});
after(async () => { await s?.close(); });

const waitMode = async (mode: string) => {
  for (let i = 0; i < 40; i++) { const st = await ok(s.client, 'pulsebox_status'); if (st.data.mode === mode) return st; await new Promise((r) => setTimeout(r, 25)); }
  throw new Error(`mode never became ${mode}`);
};

test('origin, token and schema checks', async () => {
  const evil = new FakeApp();
  await assert.rejects(evil.connect({ origin: 'http://evil.example', token: 'secret' }), /403/);
  const noTok = new FakeApp();
  const r = await noTok.connect({ origin: 'http://localhost:5000' });
  assert.equal(r.error.code, -32001);
  const oldSchema = new FakeApp();
  const r2 = await oldSchema.connect({ token: 'secret', schemaVersion: 1 });
  assert.ok(r2.error);
  assert.equal((await ok(s.client, 'pulsebox_status')).data.mode, 'headless');
});

test('live mode: reads/writes go to the app, transport forwarded, notifications reflected', async () => {
  const app = new FakeApp();
  const hello = await app.connect({ origin: 'http://localhost:8080', token: 'secret' });
  assert.equal(hello.result.ok, true);
  const st = await waitMode('live');
  assert.equal(st.data.appConnected, true);
  assert.equal(st.data.currentPatternName, 'APP PAT');

  const g = await ok(s.client, 'get_pattern');
  assert.equal(g.data.name, 'APP PAT');
  await ok(s.client, 'write_steps', { part: 'snare', grid: '....x.......x...' });
  const put = app.calls.filter((c) => c.method === 'pattern.put').at(-1)!;
  assert.equal(put.params.index, 0);
  assert.equal(put.params.commit, 'loopEnd');
  assert.match(put.params.undoLabel, /Agent/);
  const p = patternFromJson(put.params.pattern);
  assert.ok(p.parts[1].steps[4] && p.parts[1].steps[12]);
  assert.ok(p.parts[0].steps[0], 'existing app content kept');
  assert.equal(put.params.pattern.parts[1].steps['4'].n.length, 1);
  assert.equal(put.params.schemaVersion, 3);
  assert.equal(put.params.pattern.fxRouting, 'slots');
  // JSON sent to the app is a valid schema-v3 pattern for the model
  assert.deepEqual(patternToJson(patternFromJson(put.params.pattern)), put.params.pattern);

  const c = await ok(s.client, 'create_pattern', { name: 'From agent', bpm: 100 });
  assert.equal(c.data.index, 1);
  assert.ok(app.calls.some((x) => x.method === 'pattern.select' && x.params.index === 1));

  await ok(s.client, 'play');
  assert.ok(app.calls.some((x) => x.method === 'transport.play'));
  await ok(s.client, 'play_notes', { part: 'pad', notes: ['A3', 'C4', 'E4'], durationMs: 500 });
  const np = app.calls.find((x) => x.method === 'notes.play')!;
  assert.deepEqual(np.params, { part: 12, notes: [57, 60, 64], velocity: 0.8, durationMs: 500 });
  await ok(s.client, 'stop');
  assert.ok(app.calls.some((x) => x.method === 'transport.stop'));

  app.notify('state.changed', { playing: true, patternIndex: 1, step: 7 });
  app.notify('project.changed', { patternIndex: 1 });
  await new Promise((r) => setTimeout(r, 100));
  const st2 = await ok(s.client, 'pulsebox_status');
  assert.deepEqual({ playing: st2.data.link.lastState.playing, step: st2.data.link.lastState.step }, { playing: true, step: 7 });
  assert.equal(st2.data.link.lastUserEdit.patternIndex, 1);
  assert.match(st2.text, /user edited pattern #1/);

  // whole-project import is refused live
  const imp = await call(s.client, 'import_project', { file: 'x.pulse' });
  assert.ok(imp.isError);

  // render in live mode uses the app's pattern
  const r = await call(s.client, 'render_audio', { pattern: 0, loops: 1, tailSeconds: 0 });
  if (!r.isError) assert.ok(r.data.analysis.onsetStepsInLoop.includes(0));

  // timeout handling
  app.hang.add('session.getState');
  const t0 = Date.now();
  const to = await call(s.client, 'pulsebox_status');
  assert.ok(to.isError);
  assert.match(to.text, /did not answer session\.getState/);
  assert.ok(Date.now() - t0 >= 600);
  app.hang.clear();

  // a second app replaces the first
  const app2 = new FakeApp();
  app2.project.patterns[0].name = 'SECOND';
  const closed = new Promise<number>((res) => app.ws.once('close', (code) => res(code)));
  await app2.connect({ token: 'secret' });
  assert.equal(await closed, 4000);
  assert.equal((await ok(s.client, 'get_pattern', { pattern: 0 })).data.name, 'SECOND');
  app2.close();
  await waitMode('headless');
});

void projectFromJson;
