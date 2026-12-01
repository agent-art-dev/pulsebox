// Backend contract shared by the headless (project file) and live (app via
// PCP) backends. Tools are written once against this interface.

import type { Pattern, Project, Song } from '../domain/model.js';
import type { EngineTables } from '../domain/tables.js';

export interface SessionState {
  playing: boolean;
  patternIndex: number;
  step: number;
  bpm?: number;
  selectedPart?: number;
}

export interface PutOptions { select?: boolean; commit?: 'now' | 'loopEnd'; undoLabel?: string }

export interface Backend {
  readonly mode: 'live' | 'headless';
  getProject(): Promise<Project>;
  getPattern(index: number): Promise<Pattern>;
  /** true when the slot holds real content (headless: non-null slot). */
  isEmptySlot(index: number): Promise<boolean>;
  putPattern(index: number, pattern: Pattern, opts?: PutOptions): Promise<void>;
  clearSlot(index: number): Promise<void>;
  selectPattern(index: number): Promise<void>;
  getState(): Promise<SessionState>;
  /** null = not supported by this backend */
  tables(): Promise<EngineTables | null>;
  /** Song slot 0..63 (null = empty). */
  getSong(index: number): Promise<Song | null>;
  /** Replaces song slot `index` (one undo step in the app). */
  putSong(index: number, song: Song, opts?: { undoLabel?: string; select?: boolean }): Promise<void>;
}

export class BackendError extends Error {
  constructor(message: string, public hint?: string) { super(message); }
}
