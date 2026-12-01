import 'package:flutter/foundation.dart';
import 'package:pulse_engine/pulse_engine.dart';

import '../../data/models/models.dart';
import 'session_controller.dart';
import 'transport_controller.dart';

/// Ribbon arpeggiator (v3, engine `pe_ribbon`): touching the ribbon
/// auto-plays the selected part; the ribbon position sets the gate (synth
/// parts) or the retrigger resolution (drum parts); the slider picks the
/// pitch inside the pattern's arp scale ([GroovePattern.arpScale]) over
/// [GroovePattern.arpSpan] octaves around the part's base note
/// (= `Part.lastNote`).
///
/// Ribbon gestures are published as [PerfEventType.ribbon] (song event
/// recording); the notes the engine plays are reported through the output
/// event FIFO and written into the sequence by `LiveRecorder` while REC is
/// on. `GlobalSettings.arpControlSwapped` only swaps the two strips in the
/// UI.
///
/// Recording (UX v5 §2) uses the global note REC: [toggleRecord] mirrors it
/// and, with the transport stopped, starts playback (with count-in, see
/// `TransportController.toggleTake`), because ribbon notes are only
/// written while playing. [recordStatus] tells the UI what a touch will do.
class RibbonController extends SessionController {
  RibbonController(super.session);

  /// Set by `Groovebox` (REC mirror auto-starts playback).
  TransportController? transport;

  int? _part;
  double _position = 0.5;
  double _slider = 0.5;

  /// Normalized ribbon position while touched, else null.
  final ValueNotifier<double?> ribbonPosition = ValueNotifier<double?>(null);

  @override
  List<Listenable> get dependencies => <Listenable>[
    session.slices.selectedPart,
    session.slices.patternSettings,
    ...session.slices.allPartSounds,
    session.slices.settings,
  ];

  @override
  Object? selectKey() => (
    session.selectedPart,
    session.pattern.arpScale,
    session.pattern.arpSpan,
    session.part.lastNote,
    session.settings.arpControlSwapped,
  );

  bool get touching => _part != null;

  /// What touching the ribbon does now (for the hint line).
  RibbonRecordStatus get recordStatus {
    if (!session.isRecording) return RibbonRecordStatus.live;
    if (session.countingIn.value) return RibbonRecordStatus.countIn;
    return session.isPlaying ? RibbonRecordStatus.recording : RibbonRecordStatus.armed;
  }

  /// Listenables that change [recordStatus].
  List<Listenable> get recordStatusListenables => <Listenable>[
    session.recording,
    session.countingIn,
    session.readouts.playing,
  ];

  /// Mirror of the global note REC ("● Rec notes" in the Pads tile).
  /// Turning it on while stopped also starts playback (with count-in, see
  /// [TransportController.toggleTake]) so the ribbon notes land in the
  /// selected part right away.
  void toggleRecord() {
    final t = transport;
    if (t == null) {
      session.recording.value = !session.recording.value;
      return;
    }
    t.toggleTake();
  }

  /// Part the ribbon plays (the selected part while not touching).
  int get part => _part ?? session.selectedPart;
  double get position => _position;
  double get slider => _slider;
  bool get swapped => session.settings.arpControlSwapped;

  /// Drum parts: the ribbon picks the retrigger resolution.
  bool get isDrumPart {
    final p = session.pattern.parts[part];
    return p.kind == PartKind.drum || session.tables.isDrumOsc(p.oscType);
  }

  /// Resolution labels for drum parts (ribbon position 0..1 left→right).
  static const List<String> drumResolutions = <String>[
    '1/4',
    '1/8',
    '1/8T',
    '1/16',
    '1/16T',
    '1/32',
  ];

  /// Drum resolution label at [position].
  String resolutionAt(double position) {
    final i = (position.clamp(0.0, 1.0) * drumResolutions.length)
        .floor()
        .clamp(0, drumResolutions.length - 1)
        .toInt();
    return drumResolutions[i];
  }

  /// Notes the slider covers, low → high (labels for a stepped slider).
  List<int> get sliderNotes => session.pattern.arpScale.sliderNotes(
    session.pattern.parts[part].lastNote,
    session.pattern.arpSpan,
  );

  /// Note at slider position [v] (0..1).
  int noteAt(double v) {
    final notes = sliderNotes;
    if (notes.isEmpty) return session.pattern.parts[part].lastNote;
    final i = (v.clamp(0.0, 1.0) * notes.length).floor().clamp(0, notes.length - 1);
    return notes[i.toInt()];
  }

  /// Touch start on the ribbon at [position] with the slider at [slider]
  /// (default: last slider value). [retrigger] false keeps the transport
  /// grid (no immediate note).
  void touch(double position, {double? slider, bool retrigger = true}) {
    _part = session.selectedPart;
    _position = position.clamp(0.0, 1.0).toDouble();
    if (slider != null) _slider = slider.clamp(0.0, 1.0).toDouble();
    _send(true, retrigger);
    ribbonPosition.value = _position;
    notifyListeners();
  }

  /// Ribbon moved while touching.
  void move(double position) {
    if (_part == null) return;
    _position = position.clamp(0.0, 1.0).toDouble();
    _send(true, false);
    ribbonPosition.value = _position;
  }

  /// Slider moved (also while not touching: sets the next pitch).
  void setSlider(double slider) {
    _slider = slider.clamp(0.0, 1.0).toDouble();
    if (_part != null) _send(true, false);
    notifyListeners();
  }

  /// Ribbon released (sounding note released).
  void release() {
    if (_part == null) return;
    _send(false, false);
    _part = null;
    ribbonPosition.value = null;
    notifyListeners();
  }

  void _send(bool touching, bool retrigger) {
    final p = part;
    session.commands.ribbon(
      p,
      touching: touching,
      position: _position,
      slider: _slider,
      retrigger: retrigger,
    );
    session.emit(PerfEventType.ribbon, <num>[p, touching ? 1 : 0, _position, _slider]);
  }

  @override
  void dispose() {
    release();
    ribbonPosition.dispose();
    super.dispose();
  }
}

/// What a ribbon touch does with respect to recording.
enum RibbonRecordStatus {
  /// Plays live (REC off).
  live,

  /// REC armed, transport stopped: nothing is written until playback runs.
  armed,

  /// Count-in: recording starts after it.
  countIn,

  /// Notes are written into the selected part.
  recording,
}
