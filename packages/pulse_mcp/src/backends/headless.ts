// Headless backend: <workspace>/project.pulse (schema v3), kept in memory and
// written atomically after every change. Created from the factory INIT
// project (default kit, demo groove in slot 0) if missing.

import fs from 'node:fs';
import { makeProject, makePattern, makeStep, patternAt, projectFromJson, projectToJson, clonePattern, songFromJson, songToJson, KIT, type Pattern, type Project, type Song, type Json } from '../domain/model.js';
import type { Backend, PutOptions, SessionState } from './backend.js';
import type { Workspace } from './workspace.js';
import { log } from '../log.js';

/** A small starter groove so a fresh workspace is not silent. */
export function factoryProject(): Project {
  const p = makePattern({ name: 'START', bpm: 124 });
  for (const s of [0, 4, 8, 12]) p.parts[KIT.kick].steps[s] = makeStep([60], 1, 0.5);
  for (const s of [4, 12]) p.parts[KIT.clap].steps[s] = makeStep([60], 0.85, 0.5);
  for (const s of [2, 6, 10, 14]) p.parts[KIT.closedHat].steps[s] = makeStep([60], 0.7, 0.3);
  return makeProject([p]);
}

export class HeadlessBackend implements Backend {
  readonly mode = 'headless' as const;
  private project: Project;
  private mtime = 0;

  constructor(private ws: Workspace) {
    this.project = this.load();
  }

  private load(): Project {
    const f = this.ws.projectFile;
    if (!fs.existsSync(f)) {
      const pr = factoryProject();
      this.ws.writeAtomic(f, JSON.stringify(projectToJson(pr)));
      log.info(`created ${f}`);
      this.mtime = fs.statSync(f).mtimeMs;
      return pr;
    }
    const pr = projectFromJson(JSON.parse(fs.readFileSync(f, 'utf8')));
    this.mtime = fs.statSync(f).mtimeMs;
    return pr;
  }

  /** Reloads when the file was changed externally (e.g. by the user). */
  private fresh(): Project {
    try {
      const m = fs.statSync(this.ws.projectFile).mtimeMs;
      if (m !== this.mtime) this.project = this.load();
    } catch { /* deleted: keep memory copy, rewritten on next save */ }
    return this.project;
  }

  private save(): void {
    this.ws.writeAtomic(this.ws.projectFile, JSON.stringify(projectToJson(this.project)));
    this.mtime = fs.statSync(this.ws.projectFile).mtimeMs;
  }

  async getProject(): Promise<Project> { return this.fresh(); }
  async getPattern(i: number): Promise<Pattern> { return clonePattern(patternAt(this.fresh(), i)); }
  async isEmptySlot(i: number): Promise<boolean> { return this.fresh().patterns[i] === null; }

  async putPattern(i: number, p: Pattern, opts: PutOptions = {}): Promise<void> {
    const pr = this.fresh();
    pr.patterns[i] = clonePattern(p);
    if (opts.select) pr.currentPatternIndex = i;
    this.save();
  }

  async clearSlot(i: number): Promise<void> {
    this.fresh().patterns[i] = null;
    this.save();
  }

  async selectPattern(i: number): Promise<void> {
    this.fresh().currentPatternIndex = i;
    this.save();
  }

  /** Replaces the whole project (import). */
  replaceProject(pr: Project): void {
    this.project = pr;
    this.save();
  }

  async getState(): Promise<SessionState> {
    const pr = this.fresh();
    return { playing: false, patternIndex: pr.currentPatternIndex, step: -1, bpm: patternAt(pr, pr.currentPatternIndex).bpm };
  }

  async tables() { return null; }

  async getSong(i: number): Promise<Song | null> {
    const s = this.fresh().songs[i];
    return s ? songFromJson(songToJson(s)) : null;
  }

  async putSong(i: number, song: Song, opts: { select?: boolean } = {}): Promise<void> {
    const pr = this.fresh();
    pr.songs[i] = songFromJson(songToJson(song));
    if (opts.select) pr.currentSongIndex = i;
    this.save();
  }

  /** Adds/replaces a SampleMeta entry (by slot) and saves. */
  putSampleMeta(meta: { slot: number } & Record<string, Json>): void {
    const pr = this.fresh();
    pr.samples = [...pr.samples.filter((s) => !(s && typeof s === 'object' && !Array.isArray(s) && (s as Record<string, Json>).slot === meta.slot)), meta]
      .sort((a, b) => Number((a as Record<string, Json>).slot) - Number((b as Record<string, Json>).slot));
    this.save();
  }
}
