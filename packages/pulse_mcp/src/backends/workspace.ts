// Workspace directory (layout: docs/MCP.md, "Workspace"): all file
// access of the server is confined here. PULSEBOX_STUDIO (default
// ~/Music/PulseboxStudio); PULSEBOX_WORKSPACE is accepted as an alias
// (back-compat). Layout: sources/, songs/<song>/, renders/, projects/ and the
// headless project file project.pulse. Path traversal and symlink escapes are
// rejected; writes are atomic (temp file + rename).

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';

export class PathSafetyError extends Error {}

export function defaultWorkspace(): string {
  const env = process.env.PULSEBOX_STUDIO || process.env.PULSEBOX_WORKSPACE;
  if (env) return path.resolve(env.startsWith('~') ? path.join(os.homedir(), env.slice(1)) : env);
  return path.join(os.homedir(), 'Music', 'PulseboxStudio');
}

/** Folder-safe song slug ("Night Drive!" -> "night-drive"). */
export const slugify = (s: string) => s.toLowerCase().normalize('NFKD').replace(/[\u0300-\u036f]/g, '').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 48) || 'song';

export class Workspace {
  readonly root: string;
  constructor(root = defaultWorkspace()) {
    fs.mkdirSync(root, { recursive: true });
    this.root = fs.realpathSync(root);
    for (const d of ['renders', 'sources', 'songs', 'projects']) fs.mkdirSync(path.join(this.root, d), { recursive: true });
  }

  /**
   * Resolves a user-supplied relative path inside the workspace. Rejects
   * absolute paths, `..` escapes, NUL bytes and symlinks pointing outside.
   */
  resolve(rel: string, opts: { ext?: string[] } = {}): string {
    if (typeof rel !== 'string' || !rel.trim()) throw new PathSafetyError('empty path');
    if (rel.includes('\0')) throw new PathSafetyError('invalid path');
    if (path.isAbsolute(rel) || /^[a-zA-Z]:[\\/]/.test(rel) || rel.startsWith('~')) {
      throw new PathSafetyError(`"${rel}" is absolute; use a path relative to the workspace (${this.root})`);
    }
    const abs = path.resolve(this.root, rel);
    if (abs !== this.root && !abs.startsWith(this.root + path.sep)) {
      throw new PathSafetyError(`"${rel}" points outside the workspace (${this.root})`);
    }
    // symlink escape check on the deepest existing ancestor
    let probe = abs;
    while (!fs.existsSync(probe) && probe !== this.root) probe = path.dirname(probe);
    const real = fs.realpathSync(probe);
    if (real !== this.root && !real.startsWith(this.root + path.sep)) throw new PathSafetyError(`"${rel}" resolves outside the workspace via a symlink`);
    if (opts.ext && !opts.ext.some((e) => abs.toLowerCase().endsWith(e))) {
      throw new PathSafetyError(`"${rel}" must end with ${opts.ext.join(' or ')}`);
    }
    return abs;
  }

  writeAtomic(abs: string, data: string | Buffer): void {
    fs.mkdirSync(path.dirname(abs), { recursive: true });
    const tmp = path.join(path.dirname(abs), `.${path.basename(abs)}.${process.pid}.${crypto.randomBytes(4).toString('hex')}.tmp`);
    fs.writeFileSync(tmp, data);
    fs.renameSync(tmp, abs);
  }

  relative(abs: string): string {
    return path.relative(this.root, abs).split(path.sep).join('/');
  }

  get projectFile(): string { return path.join(this.root, 'project.pulse'); }
  get rendersDir(): string { return path.join(this.root, 'renders'); }
  get songsDir(): string { return path.join(this.root, 'songs'); }
  songDir(slug: string): string { return path.join(this.root, 'songs', slug); }
}
