/// Pure music-theory helpers shared by the model and the controllers:
/// note names, scales, chord sets.
library;

const List<String> _noteNames = <String>[
  'C',
  'C#',
  'D',
  'D#',
  'E',
  'F',
  'F#',
  'G',
  'G#',
  'A',
  'A#',
  'B',
];

/// Pitch class names, index 0 = C.
List<String> get pitchClassNames => _noteNames;

/// `60 -> "C4"` (MIDI 60 = middle C = C4).
String noteName(int midi) {
  if (midi < 0 || midi > 127) return '--';
  final octave = (midi ~/ 12) - 1;
  return '${_noteNames[midi % 12]}$octave';
}

bool isBlackKey(int midi) => const <int>{1, 3, 6, 8, 10}.contains(midi % 12);

/// Scales for KEY/SCALE (keyboard, chord and touch-scale pads).
enum Scale {
  chromatic('Chromatic', <int>[0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
  major('Major (Ionian)', <int>[0, 2, 4, 5, 7, 9, 11]),
  dorian('Dorian', <int>[0, 2, 3, 5, 7, 9, 10]),
  phrygian('Phrygian', <int>[0, 1, 3, 5, 7, 8, 10]),
  lydian('Lydian', <int>[0, 2, 4, 6, 7, 9, 11]),
  mixolydian('Mixolydian', <int>[0, 2, 4, 5, 7, 9, 10]),
  minor('Minor (Aeolian)', <int>[0, 2, 3, 5, 7, 8, 10]),
  locrian('Locrian', <int>[0, 1, 3, 5, 6, 8, 10]),
  harmonicMinor('Harmonic Minor', <int>[0, 2, 3, 5, 7, 8, 11]),
  melodicMinor('Melodic Minor', <int>[0, 2, 3, 5, 7, 9, 11]),
  majorPentatonic('Major Pentatonic', <int>[0, 2, 4, 7, 9]),
  minorPentatonic('Minor Pentatonic', <int>[0, 3, 5, 7, 10]),
  blues('Blues', <int>[0, 3, 5, 6, 7, 10]),
  wholeTone('Whole Tone', <int>[0, 2, 4, 6, 8, 10]),
  diminished('Diminished', <int>[0, 2, 3, 5, 6, 8, 9, 11]),
  hungarianMinor('Hungarian Minor', <int>[0, 2, 3, 6, 7, 8, 11]),
  phrygianDominant('Phrygian Dominant', <int>[0, 1, 4, 5, 7, 8, 10]),
  japanese('Japanese (In)', <int>[0, 1, 5, 7, 8]);

  const Scale(this.label, this.intervals);

  final String label;

  /// Semitone offsets from the root within one octave (ascending, 0 first).
  final List<int> intervals;

  int get length => intervals.length;

  /// The MIDI note of scale [degree] (0-based, may exceed one octave or be
  /// negative) above [root].
  int noteAt(int root, int degree) {
    final n = intervals.length;
    final octave = degree >= 0 ? degree ~/ n : -((-degree + n - 1) ~/ n);
    final idx = degree - octave * n;
    return root + 12 * octave + intervals[idx];
  }

  /// [count] consecutive scale notes starting at [root].
  List<int> notes(int root, int count) =>
      <int>[for (var d = 0; d < count; d++) noteAt(root, d)];

  /// Notes from [root] spanning [octaves] octaves, including the top root.
  List<int> notesOverOctaves(int root, int octaves) => <int>[
    for (var o = 0; o < octaves; o++)
      for (final i in intervals) root + 12 * o + i,
    root + 12 * octaves,
  ];

  /// Whether [midi] belongs to this scale with key [key] (pitch class).
  bool contains(int key, int midi) =>
      intervals.contains(((midi - key) % 12 + 12) % 12);

  /// Nearest scale note to [midi] (ties resolve downwards).
  int snap(int key, int midi) {
    for (var d = 0; d <= 6; d++) {
      if (contains(key, midi - d)) return midi - d;
      if (contains(key, midi + d)) return midi + d;
    }
    return midi;
  }

  static Scale byName(String name, [Scale fallback = Scale.minor]) {
    for (final s in values) {
      if (s.name == name) return s;
    }
    return fallback;
  }
}

/// A CHORD SET: how a chord is built on each chord pad.
///
/// [degrees]: stacked scale-degree offsets (diatonic, follow KEY/SCALE), or,
/// when [semitones] is non-null, fixed semitone offsets from the pad's root
/// note (e.g. power chords). At most 4 notes (engine limit per step).
enum ChordSet {
  triad('Triad', <int>[0, 2, 4]),
  seventh('7th', <int>[0, 2, 4, 6]),
  sus4('Sus4', <int>[0, 3, 4]),
  sus2('Sus2', <int>[0, 1, 4]),
  power('Power', <int>[0], semitones: <int>[0, 7, 12]),
  add9('Add9', <int>[0, 2, 4, 8]),
  sixth('6th', <int>[0, 2, 4, 5]),
  spread('Spread', <int>[0, 4, 9]);

  const ChordSet(this.label, this.degrees, {this.semitones});

  final String label;
  final List<int> degrees;
  final List<int>? semitones;

  /// Chord notes for chord pad [degree] of [scale] in [key] at [baseNote]
  /// (MIDI note of the key root in the current octave). Chromatic and
  /// non-heptatonic scales build diatonic chords over the major/minor scale
  /// that best matches (major for chromatic).
  List<int> chordFor(Scale scale, int baseNote, int degree) {
    final s = scale.length == 7 ? scale : _harmonicBase(scale);
    final root = s.noteAt(baseNote, degree);
    final fixed = semitones;
    final notes = fixed != null
        ? <int>[for (final o in fixed) root + o]
        : <int>[for (final d in degrees) s.noteAt(baseNote, degree + d)];
    return <int>[
      for (final n in notes)
        if (n >= 0 && n <= 127) n,
    ];
  }

  static Scale _harmonicBase(Scale s) => switch (s) {
    Scale.minorPentatonic ||
    Scale.blues ||
    Scale.japanese ||
    Scale.hungarianMinor => Scale.minor,
    Scale.diminished => Scale.harmonicMinor,
    _ => Scale.major,
  };

  static ChordSet fromIndex(int i) =>
      (i >= 0 && i < values.length) ? values[i] : triad;
}

/// Roman numeral label of a chord pad (1-based degree within the scale).
String degreeLabel(Scale scale, int degree) {
  const roman = <String>['I', 'II', 'III', 'IV', 'V', 'VI', 'VII', 'VIII'];
  final n = scale.length >= 7 && scale.length <= 8 ? scale.length : 7;
  final d = degree % n;
  final octave = degree ~/ n;
  final r = d < roman.length ? roman[d] : '${d + 1}';
  return octave == 0 ? r : "$r'";
}

/// Scales of the ribbon arpeggiator's slider (v3, 31 entries). Each is a
/// 12-bit pitch-class mask relative to the part's centre note
/// (`PE_G_ARP_SCALE_MASK`, bit n = n semitones above the root).
///
/// Separate from [Scale] (KEY/SCALE of pads and chords) so existing code
/// that switches over [Scale] is unaffected.
enum ArpScale {
  chromatic('Chromatic', <int>[0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]),
  ionian('Ionian', <int>[0, 2, 4, 5, 7, 9, 11]),
  dorian('Dorian', <int>[0, 2, 3, 5, 7, 9, 10]),
  phrygian('Phrygian', <int>[0, 1, 3, 5, 7, 8, 10]),
  lydian('Lydian', <int>[0, 2, 4, 6, 7, 9, 11]),
  mixolydian('Mixolydian', <int>[0, 2, 4, 5, 7, 9, 10]),
  aeolian('Aeolian', <int>[0, 2, 3, 5, 7, 8, 10]),
  locrian('Locrian', <int>[0, 1, 3, 5, 6, 8, 10]),
  majorBlues('Major Blues', <int>[0, 2, 3, 4, 7, 9]),
  minorBlues('Minor Blues', <int>[0, 3, 5, 6, 7, 10]),
  diminished('Diminished', <int>[0, 2, 3, 5, 6, 8, 9, 11]),
  combinationDim('Combination Dim', <int>[0, 1, 3, 4, 6, 7, 9, 10]),
  majorPenta('Major Penta', <int>[0, 2, 4, 7, 9]),
  minorPenta('Minor Penta', <int>[0, 3, 5, 7, 10]),
  ragaBhairav('Raga Bhairav', <int>[0, 1, 4, 5, 7, 8, 11]),
  ragaGamanasrama('Raga Gamanasrama', <int>[0, 1, 4, 6, 7, 9, 11]),
  ragaTodi('Raga Todi', <int>[0, 1, 3, 6, 7, 8, 11]),
  spanish('Spanish', <int>[0, 1, 3, 4, 5, 6, 8, 10]),
  gypsy('Gypsy', <int>[0, 2, 3, 6, 7, 8, 11]),
  arabian('Arabian', <int>[0, 2, 4, 5, 6, 8, 10]),
  egyptian('Egyptian', <int>[0, 2, 5, 7, 10]),
  hawaiian('Hawaiian', <int>[0, 2, 3, 7, 9]),
  pelog('Pelog', <int>[0, 1, 3, 7, 8]),
  miyakobushi('Miyakobushi', <int>[0, 1, 5, 7, 8]),
  ryukyu('Ryukyu', <int>[0, 4, 5, 7, 11]),
  wholeTone('Whole Tone', <int>[0, 2, 4, 6, 8, 10]),
  major3rd('Major 3rds', <int>[0, 4, 8]),
  minor3rd('Minor 3rds', <int>[0, 3, 6, 9]),
  fourths('4ths', <int>[0, 5, 10]),
  fifths('5ths', <int>[0, 7]),
  octaves('Octaves', <int>[0]);

  const ArpScale(this.label, this.intervals);

  final String label;

  /// Semitone offsets within one octave (ascending, 0 first).
  final List<int> intervals;

  /// `PE_G_ARP_SCALE_MASK` value.
  int get mask {
    var m = 0;
    for (final i in intervals) {
      m |= 1 << i;
    }
    return m;
  }

  /// Slider notes as the engine maps the slider (`pe_ribbon`): [span]
  /// octaves around [centre] (span 1: centre..+12, 2: -12..+12,
  /// 3: -12..+24, 4: -24..+24), clamped to 0..127, ascending.
  List<int> sliderNotes(int centre, int span) {
    final s = span.clamp(1, 4).toInt();
    final low = centre - 12 * (s ~/ 2);
    return <int>[
      for (var o = 0; o < s; o++)
        for (final i in intervals)
          if (low + 12 * o + i >= 0 && low + 12 * o + i <= 127) low + 12 * o + i,
      if (low + 12 * s >= 0 && low + 12 * s <= 127) low + 12 * s,
    ];
  }

  static ArpScale byName(String name, [ArpScale fallback = ArpScale.chromatic]) {
    for (final s in values) {
      if (s.name == name) return s;
    }
    return fallback;
  }

  /// The first scale with [mask], or null.
  static ArpScale? fromMask(int mask) {
    for (final s in values) {
      if (s.mask == mask) return s;
    }
    return null;
  }
}
