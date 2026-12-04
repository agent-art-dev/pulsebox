"""Composer for the Pulsebox v3.1 example patterns (A11–A16).

Writes app pattern JSON (same format as GroovePattern.toJson) so the
patterns can be rendered with the MCP engine and shipped as factory data.

    python3 tools/examples/compose.py            # -> app/lib/data/presets/factory_examples.g.dart
    python3 tools/examples/compose.py --json DIR # -> DIR/11.json .. 16.json (for rendering)
Every pattern is through-composed: one melody across all bars over a chord
progression, bass following the harmony, drums with variation and fills.
"""
import copy
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
INIT = json.load(open(os.path.join(HERE, 'init_pattern.json')))
KICK, SNARE, CLAP, CHAT, OHAT, TOM, PERC, CYM, RIM, SHAK, BASS, LEAD, PAD, CHORD, PLUCK, FX = range(16)

DRUM_TRIM = 0.6
SUSTAIN = dict(ampEg=0)  # gate envelope: notes hold their written length

NOTE = {'C': 0, 'D': 2, 'E': 4, 'F': 5, 'G': 7, 'A': 9, 'B': 11}


def midi(name):
    m = re.fullmatch(r'([A-G])([#b]?)(-?\d)', name)
    assert m, name
    n = NOTE[m.group(1)] + (1 if m.group(2) == '#' else -1 if m.group(2) == 'b' else 0)
    return n + 12 * (int(m.group(3)) + 1)


QUAL = {
    '': [0, 4, 7], 'm': [0, 3, 7], '7': [0, 4, 7, 10], 'm7': [0, 3, 7, 10], 'maj7': [0, 4, 7, 11],
    'sus4': [0, 5, 7], 'sus2': [0, 2, 7], 'dim': [0, 3, 6], 'm9': [0, 3, 7, 10, 14], 'add9': [0, 4, 7, 14],
    '6': [0, 4, 7, 9], 'm6': [0, 3, 7, 9],
}


def chord(sym):
    m = re.fullmatch(r'([A-G][#b]?)(.*)', sym)
    root = midi(m.group(1) + '0') - 12  # pitch class
    return root % 12, QUAL[m.group(2)]


def voicing(sym, center=60, prev=None):
    """Close voicing near `center` (voice-led to `prev`)."""
    pc, iv = chord(sym)
    best = None
    for base in range(center - 18, center + 6):
        if base % 12 != pc:
            continue
        for inv in range(len(iv)):
            notes = sorted(base + iv[(i + inv) % len(iv)] + (12 if i + inv >= len(iv) else 0) for i in range(len(iv)))
            mid = sum(notes) / len(notes)
            cost = abs(mid - center)
            if prev:
                cost = sum(min(abs(n - p) for p in prev) for n in notes) + 0.3 * abs(mid - center)
            if best is None or cost < best[0]:
                best = (cost, notes)
    return best[1]


def root(sym, octave):
    pc, _ = chord(sym)
    return pc + 12 * (octave + 1)


class Pattern:
    def __init__(self, name, bpm, bars, key, scale='minor', swing=0.0):
        self.p = copy.deepcopy(INIT)
        self.p.update(name=name, bpm=float(bpm), lengthBars=bars, key=key, scale=scale, swing=swing)
        self.bars = bars
        self.steps = bars * 16
        for part in self.p['parts']:
            part.pop('steps', None)
            part.pop('motion', None)

    # ---- sound
    def sound(self, part, osc=None, filt=None, name=None, **params):
        x = self.p['parts'][part]
        if osc:
            x['tables']['oscType'] = osc
        if filt:
            x['tables']['filterType'] = filt
        if name:
            x['name'] = name
        x['p'].update({k: float(v) for k, v in params.items()})

    def mfx(self, query):
        self.p['tables']['mfx'] = query

    # ---- steps
    def put(self, part, step, notes, vel=0.85, gate=0.5, **flags):
        if step < 0 or step >= self.steps:
            return
        st = {'n': notes, 'v': round(vel, 3), 'g': round(gate, 3)}
        st.update(flags)
        self.p['parts'][part].setdefault('steps', {})[str(step)] = st

    def drum(self, part, grid, vel=None, start=0, **flags):
        """grid: X accent, x normal, o soft, . off (spaces / | ignored)."""
        g = grid.replace(' ', '').replace('|', '')
        v = {'X': 1.0, 'x': 0.85, 'o': 0.5}
        if vel:
            v.update(vel)
        for i, c in enumerate(g):
            if c in v:
                self.put(part, start + i, [60], v[c], 0.5, **flags)

    def flag(self, part, steps, **flags):
        s = self.p['parts'][part].get('steps', {})
        for k in steps:
            if str(k) in s:
                s[str(k)].update(flags)

    def melody(self, part, line, start=0, vel=0.8, legato=False, accents=()):
        """`line`: tokens NOTE/len or r/len (len in steps), | ignored.
        Chords as A4+C5+E5/len. Returns the end step."""
        t = start
        for tok in line.replace('|', ' ').split():
            n, ln = tok.split('/')
            ln = float(ln)
            if n != 'r':
                notes = [midi(x) for x in n.split('+')]
                g = ln if legato else max(0.3, ln * 0.85)
                v = vel + (0.12 if t in accents else 0) - (0.08 if t % 4 == 2 else 0)
                self.put(part, int(t), notes, min(1.0, v), g)
            t += ln
        return t

    def length(self, part, n):
        self.p['parts'][part]['p']['partLength'] = float(n)

    def motion(self, part, param, points, mode=1):
        self.p['parts'][part].setdefault('motion', {})[param] = {str(k): v for k, v in points.items()}
        self.p['parts'][part]['p']['motionSeq'] = float(mode)

    def json(self):
        # mix: drums sit lower so the melodic parts carry the music
        for i, part in enumerate(self.p['parts']):
            if i <= SHAK and 'level' in part['p'] and not part['p'].get('_keep'):
                part['p']['level'] = round(part['p']['level'] * DRUM_TRIM, 3)
            part['p'].pop('_keep', None)
        for part in self.p['parts']:
            if 'steps' in part:
                part['steps'] = dict(sorted(part['steps'].items(), key=lambda kv: int(kv[0])))
        return self.p


def check_line(line, bars):
    total = sum(float(t.split('/')[1]) for t in line.replace('|', ' ').split())
    assert abs(total - bars * 16) < 1e-6, (total, bars * 16, line[:40])


# ===========================================================================
# A11  ZAAG RUNNER – hardtekk, F# minor, 158 BPM, 4 bars
# F#m | D | A | E   – call (bars 1–2) and answer (bars 3–4)
# ===========================================================================
def zaag_runner():
    P = Pattern('ZAAG RUNNER', 158, 4, key=6)
    prog = ['F#m', 'D', 'A', 'E']
    P.mfx('bpm delay|delay')
    # drums
    P.sound(KICK, osc='Kick Zaag', oscEdit=0.3, oscEdit2=0.5, level=1.0)
    P.drum(KICK, 'X...x...x...x...|X...x...x...x...|X...x...x...x...|X...x...x...x.x.')
    P.drum(KICK, '..............x.', start=48, vel={'x': 0.8}, c='FILL')
    P.drum(CLAP, '....x.......x...' * 3 + '....x.......x.xx', vel={'x': 0.8})
    P.drum(OHAT, '..x...x...x...x.' * 4, vel={'x': 0.7})
    P.drum(CHAT, ('x.ox' * 4) * 3 + 'x.oxx.oxxxxxxxxx', vel={'x': 0.55, 'o': 0.3})
    P.flag(CHAT, [s for s in range(64) if s % 4 == 2], p=65)
    P.drum(CYM, 'x' + '.' * 63, vel={'x': 0.6})
    P.flag(CYM, [0], c='1ST')
    # zaag bass: rolling off-16ths on the root, octave hop on the last 16th of a beat
    P.sound(BASS, osc='Zaag Bass', oscEdit=0.45, oscEdit2=0.3, cutoff=0.62, resonance=0.25,
            egInt=0.3, decay=0.28, level=1.0, **SUSTAIN)
    for bar, ch in enumerate(prog):
        r = root(ch, 1) if root(ch, 1) >= 30 else root(ch, 2)
        for s in range(16):
            if s % 4 == 0:
                continue
            n = r + (12 if s % 4 == 3 else 0)
            if bar == 3 and s >= 13:  # walk up into F# again: E F# G#
                n = [r + 2, r + 4, r + 5][s - 13] if s < 16 else n
            P.put(BASS, bar * 16 + s, [n], 0.9 if s % 4 == 2 else 0.75, 0.35)
    # lead: supersaw hook (mono, legato), call + answer
    P.sound(LEAD, osc='Supersaw', filt='LPF 12', cutoff=0.68, resonance=0.15, egInt=0.2,
            voiceAssign=1, glide=0.08, level=0.9, mfxSend=1, fxSelect=2, **SUSTAIN)
    line = ('C#5/2 F#5/2 A5/2 G#5/1 F#5/1 E5/2 F#5/4 r/2 |'
            'F#5/2 A5/2 D6/3 C#6/1 A5/2 F#5/2 A5/4 |'
            'E5/2 A5/2 C#6/2 B5/1 A5/1 G#5/2 A5/4 r/2 |'
            'G#5/2 B5/2 E6/3 D6/1 C#6/2 B5/2 G#5/2 E5/2')
    check_line(line, 4)
    P.melody(LEAD, line, vel=0.85, accents={0, 16, 32, 48})
    # harmony bed: soft chords on beat 1 of every bar
    P.sound(PAD, osc='Supersaw', cutoff=0.42, attack=0.35, level=0.55, fxSelect=1, mfxSend=1, **SUSTAIN)
    prev = None
    for bar, ch in enumerate(prog):
        prev = voicing(ch, 62, prev)
        P.put(PAD, bar * 16, prev, 0.6, 15.5)
    # chord stabs on the off-beats of beat 2 and 4 (classic hardtekk stab)
    P.sound(CHORD, osc='Chord Saw', cutoff=0.62, decay=0.35, egInt=0.4, level=1.0, fxSelect=2, mfxSend=1)
    for bar, ch in enumerate(prog):
        v = voicing(ch, 66)
        for s in (6, 14):
            P.put(CHORD, bar * 16 + s, v, 0.7, 0.4)
    return P


# ===========================================================================
# A12  POLY DRIFT – minimal techno, A minor, 124 BPM, 4 bars
# Am7 | Am7 | Fmaj7 | G6 – a 5-step pentatonic pluck against 16-step drums,
# hats / rim / shaker in 3 / 5 / 7 (polymeter), lead phrase over 4 bars
# ===========================================================================
def poly_drift():
    P = Pattern('POLY DRIFT', 124, 4, key=9)
    prog = ['Am7', 'Am7', 'Fmaj7', 'G6']
    P.mfx('tape delay|delay')
    P.drum(KICK, 'X...x...x...x...' * 3 + 'X...x...x...x.o.')
    P.drum(CLAP, '....x.......x...' * 4, vel={'x': 0.75})
    P.flag(CLAP, [12, 28, 44, 60], m=3)  # laid back
    P.drum(CHAT, 'x.o')
    P.length(CHAT, 3)
    P.drum(RIM, 'x..o.', vel={'x': 0.55, 'o': 0.35})
    P.length(RIM, 5)
    P.drum(SHAK, 'o.oo.o.', vel={'o': 0.32})
    P.length(SHAK, 7)
    P.drum(OHAT, '..x...x...x...x.' * 4, vel={'x': 0.5})
    P.flag(OHAT, [s for s in range(64) if s % 8 == 6], p=70)
    P.drum(PERC, '......x.........' '..........x.....' '......x.........' '..........x..x..', vel={'x': 0.45})
    P.flag(PERC, [6, 38], c='1:2')
    # bass: FM growl, root on 1, syncopated pickups, follows the chords
    P.sound(BASS, osc='FM Growl', filt='LPF 24', oscEdit=0.2, oscEdit2=0.25, cutoff=0.45,
            resonance=0.2, egInt=0.35, decay=0.4, level=0.95, **SUSTAIN)
    for bar, ch in enumerate(prog):
        r = root(ch, 1)
        for s, n, v in [(0, r, 0.9), (3, r, 0.6), (7, r + 12, 0.55), (10, r, 0.8), (14, r + 7, 0.6)]:
            P.put(BASS, bar * 16 + s, [n], v, 0.45)
    P.motion(BASS, 'oscEdit', {0: 0.15, 32: 0.5, 63: 0.2})
    # polymeter pluck: A C E D G (A minor pentatonic) in 5 steps
    P.sound(PLUCK, osc='Pluck Bell', cutoff=0.75, decay=0.55, level=1.0, fxSelect=2, mfxSend=1)
    for i, n in enumerate(['A4', 'C5', 'E5', 'D5', 'G4']):
        P.put(PLUCK, i, [midi(n)], 0.7 if i == 0 else 0.5, 0.5)
    P.length(PLUCK, 5)
    # dub chord stabs, syncopated
    P.sound(CHORD, osc='E-Piano FM', cutoff=0.7, decay=0.6, level=1.0, fxSelect=2, mfxSend=1)
    prev = None
    for bar, ch in enumerate(prog):
        prev = voicing(ch, 62, prev)
        for s in (3, 10):
            P.put(CHORD, bar * 16 + s, prev, 0.65 if s == 3 else 0.5, 0.35)
    # lead phrase across the 4 bars
    P.sound(LEAD, osc='Wavetable Glass', cutoff=0.62, level=0.85, voiceAssign=1, fxSelect=2, mfxSend=1, **SUSTAIN)
    line = ('r/8 E5/2 G5/2 A5/4 |'
            'G5/3 E5/3 D5/2 E5/8 |'
            'r/4 C5/2 E5/2 F5/4 E5/4 |'
            'D5/3 E5/3 G5/2 A5/8')
    check_line(line, 4)
    P.melody(LEAD, line, vel=0.7)
    return P


# ===========================================================================
# A13  TRAP SIX – trap, C minor, 140 BPM (half time), 6 bars
# Cm | Ab | Eb | Bb | Cm | G – bell melody, gliding 808, hat rolls
# ===========================================================================
def trap_six():
    P = Pattern('TRAP SIX', 140, 6, key=0)
    prog = ['Cm', 'Ab', 'Eb', 'Bb', 'Cm', 'G']
    P.mfx('reverb hall|reverb')
    P.p['rollType'] = 3
    kicks = ['x......x..x.....', 'x.........x...x.', 'x......x..x.....', 'x.....x...x..x..',
             'x......x..x.....', 'x.........x.x.x.']
    P.sound(KICK, osc='Kick 808', level=0.9)
    P.drum(KICK, ''.join(kicks))
    P.drum(SNARE, '........X.......' * 6)
    P.drum(SNARE, '..............o.' + '.' * 16 + '..............o.' + '.' * 16 + '..............o.' + '......o.........', vel={'o': 0.35})
    P.flag(SNARE, [14, 46, 78], m=-2)
    hats = ['x.x.x.x.x.x.x.x.', 'x.x.x.xxx.x.x.x.', 'x.x.x.x.x.xxx.x.', 'x.x.xxx.x.x.x.xx',
            'x.x.x.x.x.x.x.x.', 'x.x.x.xxxxxxxxxx']
    P.drum(CHAT, ''.join(hats), vel={'x': 0.6})
    for bar, s in [(0, 14), (1, 6), (2, 10), (3, 4), (3, 14), (4, 6), (5, 12)]:
        P.p['parts'][CHAT].setdefault('motion', {}).setdefault('roll', {})[str(bar * 16 + s)] = 1.0
    P.drum(OHAT, '.' * 16 + '...........x....' + '.' * 32 + '...........x....' + '.' * 16, vel={'x': 0.5})
    P.drum(CYM, 'x' + '.' * 95, vel={'x': 0.6})
    P.flag(CYM, [0], c='1ST')
    # 808 with glide
    P.sound(BASS, osc='808 Bass', filt='Off', oscEdit=0.3, oscEdit2=0.35, glide=0.25,
            voiceAssign=1, level=0.95, **SUSTAIN)
    rhythm = [(0, 0, 1.0), (7, 0, 0.8), (10, 0, 0.9), (14, 12, 0.7)]
    for bar, ch in enumerate(prog):
        r = root(ch, 1) if root(ch, 1) >= 31 else root(ch, 2)
        for s, off, v in rhythm:
            if bar % 2 == 1 and s == 14:
                continue
            P.put(BASS, bar * 16 + s, [r + off], v, 2.5 if s == 0 else 1.5)
    # bell melody across 6 bars (question bars 1–2, answer 3–4, cadence 5–6)
    P.sound(LEAD, osc='Piano', cutoff=0.85, decay=0.8, level=1.0, voiceAssign=2, fxSelect=1, mfxSend=1)
    line = ('G5/3 Eb5/3 C5/2 D5/2 Eb5/2 G5/4 |'
            'Ab5/3 G5/3 Eb5/2 C5/4 r/4 |'
            'Bb5/3 G5/3 Eb5/2 F5/2 G5/2 Bb5/4 |'
            'D6/3 C6/3 Bb5/2 F5/4 r/4 |'
            'G5/3 Eb5/3 C5/2 D5/2 Eb5/2 G5/4 |'
            'B5/3 G5/3 D5/2 F5/2 D5/2 B4/4')
    check_line(line, 6)
    P.melody(LEAD, line, vel=0.75, accents={0, 32, 64})
    # dark pad
    P.sound(PAD, osc='Granular Pad', cutoff=0.4, attack=0.5, level=0.3, fxSelect=1, mfxSend=1, **SUSTAIN)
    prev = None
    for bar, ch in enumerate(prog):
        prev = voicing(ch, 58, prev)
        P.put(PAD, bar * 16, prev, 0.6, 15.5)
    return P


# ===========================================================================
# A14  GROWL SIX – liquid drum & bass, E minor, 174 BPM, 6 bars
# Em | C | G | D | Em | B7 – e-piano melody in half notes, reese bass
# ===========================================================================
def growl_six():
    P = Pattern('GROWL SIX', 174, 6, key=4)
    prog = ['Em', 'C', 'G', 'D', 'Em', 'B7']
    P.mfx('reverb hall|reverb')
    kick = ['X.........x.....', 'x.x.......x.....', 'X.........x.....', 'x.x.......x..x..',
            'X.........x.....', 'x.x.......x.x...']
    P.drum(KICK, ''.join(kick))
    P.drum(SNARE, '....X.......X...' * 5 + '....X.......X.xx')
    P.drum(SNARE, '.......o.o....o.' * 6, vel={'o': 0.3})
    P.flag(SNARE, [b * 16 + s for b in range(6) for s in (7, 9, 14)], p=55, m=1)
    P.drum(CHAT, 'x.x.x.x.x.x.x.x.' * 6, vel={'x': 0.5})
    P.flag(CHAT, [s for s in range(96) if s % 4 == 2], m=-1)
    P.drum(SHAK, 'o.oo.o', vel={'o': 0.28})
    P.length(SHAK, 6)
    P.drum(TOM, '.' * 80 + '..........x.x.xx', vel={'x': 0.7})
    P.flag(TOM, [90, 92, 94, 95], c='1:2')
    P.drum(CYM, 'x' + '.' * 63 + 'x' + '.' * 31, vel={'x': 0.5})
    # reese bass, long notes on the roots with a moving fifth
    P.sound(BASS, osc='Reese', filt='LPF 24', cutoff=0.42, resonance=0.25, egInt=0.25,
            voiceAssign=1, glide=0.15, level=0.7, **SUSTAIN)
    for bar, ch in enumerate(prog):
        r = root(ch, 1) if root(ch, 1) >= 28 else root(ch, 2)
        P.put(BASS, bar * 16, [r], 0.95, 6)
        P.put(BASS, bar * 16 + 6, [r + 7], 0.75, 3.5)
        P.put(BASS, bar * 16 + 10, [r + 12], 0.8, 2)
        P.put(BASS, bar * 16 + 13, [r], 0.7, 2.5)
    P.motion(BASS, 'cutoff', {0: 0.32, 24: 0.55, 48: 0.35, 72: 0.6, 95: 0.38})
    # e-piano melody (long notes, singable)
    P.sound(LEAD, osc='E-Piano FM', cutoff=0.7, level=0.85, voiceAssign=2, fxSelect=1, mfxSend=1, **SUSTAIN)
    line = ('B5/6 G5/2 E5/4 F#5/4 |'
            'G5/6 E5/2 C5/8 |'
            'D6/6 B5/2 G5/4 A5/4 |'
            'F#5/6 A5/2 D6/8 |'
            'B5/4 E6/4 D6/4 B5/4 |'
            'A5/4 F#5/4 D#5/4 B4/4')
    check_line(line, 6)
    P.melody(LEAD, line, vel=0.72)
    P.sound(PAD, osc='String', cutoff=0.6, attack=0.55, level=0.9, fxSelect=1, mfxSend=1, **SUSTAIN)
    prev = None
    for bar, ch in enumerate(prog):
        prev = voicing(ch, 60, prev)
        P.put(PAD, bar * 16, prev, 0.6, 15.5)
    return P


# ===========================================================================
# A15  HARDSTYLE STORY – euphoric hardstyle, G minor, 150 BPM, 8 bars
# Gm | Eb | Bb | F (×2) – bars 1–4 intro: the melody on piano over the pad,
# bars 5–8 drop: the same melody on supersaw, Kick Hardstyle, off-beat bass
# ===========================================================================
def hardstyle_story():
    P = Pattern('HARDSTYLE STORY', 150, 8, key=7)
    prog = ['Gm', 'Eb', 'Bb', 'F'] * 2
    P.mfx('reverb hall|reverb')
    none = '.' * 16
    P.sound(KICK, osc='Kick Hardstyle', oscEdit=0.55, oscEdit2=0.5, level=1.0, _keep=1)
    P.drum(KICK, 'x.......x.......' * 2 + 'x...x...x...x...' + 'x...x...x...x.x.' + 'X...X...X...X...' * 3 + 'X...X...X...X.X.')
    P.drum(CLAP, none * 4 + '....x.......x...' * 4, vel={'x': 0.8})
    P.drum(OHAT, none * 4 + '..x...x...x...x.' * 4, vel={'x': 0.6})
    P.drum(SNARE, none * 3 + 'x...x...x.x.xxxx' + none * 3 + '........xxxxxxxx', vel={'x': 0.55})
    for s in range(60, 64):
        P.p['parts'][SNARE].setdefault('motion', {}).setdefault('roll', {})[str(s)] = 1.0
    P.drum(CYM, none * 4 + 'x' + '.' * 63, vel={'x': 0.8})
    hook = ('D5/2 G5/2 Bb5/2 A5/2 G5/2 F5/2 G5/4 |'
            'G5/2 Bb5/2 D6/3 C6/1 Bb5/2 A5/2 G5/4 |'
            'F5/2 Bb5/2 D6/2 C6/2 Bb5/2 A5/2 F5/4 |'
            'A5/2 C6/2 F6/3 Eb6/1 D6/2 C6/2 A5/4 |')
    ending = ('D5/2 G5/2 Bb5/2 A5/2 G5/2 F5/2 G5/4 |'
              'G5/2 Bb5/2 D6/3 C6/1 Bb5/2 A5/2 G5/4 |'
              'F5/2 Bb5/2 D6/2 C6/2 Bb5/2 A5/2 F5/4 |'
              'A5/2 C6/2 D6/4 A5/2 F5/2 D5/4')
    check_line(hook, 4)
    check_line(ending, 4)
    # intro: piano, drop: supersaw lead
    P.sound(PLUCK, osc='Piano', cutoff=0.75, decay=0.75, level=0.9, voiceAssign=2, fxSelect=1, mfxSend=1, name='PIANO')
    P.melody(PLUCK, hook, vel=0.7)
    P.sound(LEAD, osc='Supersaw', filt='LPF 12', cutoff=0.72, resonance=0.1, decay=0.6, voiceAssign=1,
            glide=0.06, level=0.9, fxSelect=1, mfxSend=1, **SUSTAIN)
    P.melody(LEAD, ending, start=64, vel=0.85, accents={64, 80, 96, 112})
    P.sound(PAD, osc='Supersaw', cutoff=0.4, attack=0.45, level=0.55, fxSelect=1, mfxSend=1, **SUSTAIN)
    prev = None
    for bar, ch in enumerate(prog):
        prev = voicing(ch, 62, prev)
        P.put(PAD, bar * 16, prev, 0.6, 15.5)
    P.motion(PAD, 'cutoff', {0: 0.3, 63: 0.62, 64: 0.5, 127: 0.55})
    # drop bass: off-beat, follows the roots
    P.sound(BASS, osc='Saw', filt='LPF 24', cutoff=0.5, resonance=0.3, egInt=0.4, decay=0.3, level=0.95, **SUSTAIN)
    for bar in range(4, 8):
        r = root(prog[bar], 2) if root(prog[bar], 1) < 31 else root(prog[bar], 1)
        for s in (2, 6, 10, 14):
            P.put(BASS, bar * 16 + s, [r], 0.85, 1.4)
    return P


# ===========================================================================
# A16  SUNRISE EIGHT – melodic house, D minor, 122 BPM, 8 bars
# Dm | Bb | F | C | Dm | Bb | Gm | A – two 4-bar phrases, the second one
# answers and ends on the dominant (A) back into Dm
# ===========================================================================
def sunrise_eight():
    P = Pattern('SUNRISE EIGHT', 122, 8, key=2, swing=0.05)
    prog = ['Dm', 'Bb', 'F', 'C', 'Dm', 'Bb', 'Gm', 'A']
    P.mfx('tape delay|delay')
    P.drum(KICK, 'X...x...x...x...' * 7 + 'X...x...x...x.x.')
    P.drum(CLAP, '....x.......x...' * 8, vel={'x': 0.7})
    P.drum(CHAT, '..x...x...x...x.' * 8, vel={'x': 0.6})
    P.drum(SHAK, 'o.oo.', vel={'o': 0.3})
    P.length(SHAK, 5)
    P.drum(PERC, '.' * 112 + '..x.x.x.xxx.xxxx', vel={'x': 0.5})
    P.flag(PERC, list(range(112, 128)), c='FILL')
    P.drum(OHAT, '.' * 112 + '..............x.', vel={'x': 0.55})
    P.drum(CYM, 'x' + '.' * 63 + 'x' + '.' * 63, vel={'x': 0.45})
    # bass: root on 1, off-beat octaves, approach note into the next bar
    P.sound(BASS, filt='LPF 24', cutoff=0.45, resonance=0.25, egInt=0.35, decay=0.35, level=0.95, **SUSTAIN)
    for bar, ch in enumerate(prog):
        r = root(ch, 1) if root(ch, 1) >= 31 else root(ch, 2)
        nxt = root(prog[(bar + 1) % 8], 1)
        nxt = nxt if nxt >= 31 else nxt + 12
        for s, n, v in [(0, r, 0.95), (2, r + 12, 0.6), (6, r + 12, 0.6), (8, r, 0.8), (10, r + 12, 0.6),
                        (14, nxt - 1 if (nxt - r) % 12 not in (0,) else r + 7, 0.7)]:
            P.put(BASS, bar * 16 + s, [n], v, 0.45)
    # arpeggio (pluck bell, 3-3-2 rhythm through the chord tones)
    P.sound(PLUCK, osc='Pluck Bell', cutoff=0.7, decay=0.5, level=0.95, voiceAssign=2, fxSelect=2, mfxSend=1)
    prev = None
    for bar, ch in enumerate(prog):
        prev = voicing(ch, 67, prev)
        tones = prev + [prev[0] + 12]
        for i, s in enumerate([0, 3, 6, 8, 11, 14]):
            P.put(PLUCK, bar * 16 + s, [tones[i % len(tones)]], 0.6 if i == 0 else 0.45, 0.4)
    P.flag(PLUCK, [b * 16 + 11 for b in range(8)], p=75)
    # melody (two answering 4-bar phrases)
    P.sound(LEAD, osc='Wavetable Glass', cutoff=0.7, level=0.95, voiceAssign=2, fxSelect=1, mfxSend=1, **SUSTAIN)
    line = ('A5/3 F5/3 D5/2 E5/2 F5/2 A5/4 |'
            'D6/3 C6/3 Bb5/2 A5/4 F5/4 |'
            'C6/3 A5/3 F5/2 G5/2 A5/2 C6/4 |'
            'E6/3 D6/3 C6/2 G5/4 E5/4 |'
            'A5/3 F5/3 D5/2 E5/2 F5/2 A5/4 |'
            'D6/3 F6/3 D6/2 C6/4 Bb5/4 |'
            'Bb5/3 A5/3 G5/2 D5/2 F5/2 G5/4 |'
            'E5/3 C#6/3 E6/2 C#6/4 A5/4')
    check_line(line, 8)
    P.melody(LEAD, line, vel=0.75, accents={0, 32, 64, 96})
    P.sound(PAD, osc='Granular Pad', cutoff=0.42, attack=0.5, level=0.3, fxSelect=1, mfxSend=1, **SUSTAIN)
    prev = None
    for bar, ch in enumerate(prog):
        prev = voicing(ch, 60, prev)
        P.put(PAD, bar * 16, prev, 0.55, 15.5)
    P.motion(PAD, 'cutoff', {0: 0.32, 64: 0.6, 127: 0.42})
    return P


ALL = [zaag_runner, poly_drift, trap_six, growl_six, hardstyle_story, sunrise_eight]

DART_OUT = os.path.join(HERE, '..', '..', 'app', 'lib', 'data', 'presets',
                        'factory_examples.g.dart')


def write_dart(path):
    lines = [
        '// GENERATED by tools/examples/compose.py - do not edit by hand.',
        '// The v3.1 example patterns (A11-A16) as GroovePattern JSON.',
        '',
        'const List<String> factoryExampleJson = <String>[',
    ]
    for f in ALL:
        s = json.dumps(f().json(), separators=(',', ':'), ensure_ascii=True)
        assert "'''" not in s
        lines.append("  r'''" + s + "''',")
    lines.append('];')
    open(path, 'w').write('\n'.join(lines) + '\n')
    print('wrote', os.path.normpath(path))


if __name__ == '__main__':
    if len(sys.argv) > 2 and sys.argv[1] == '--json':
        out = sys.argv[2]
        os.makedirs(out, exist_ok=True)
        for i, f in enumerate(ALL):
            p = f().json()
            json.dump(p, open(f'{out}/{i + 11}.json', 'w'), indent=1)
            print(i + 11, p['name'], p['lengthBars'], 'bars')
    else:
        write_dart(sys.argv[1] if len(sys.argv) > 1 else DART_OUT)
