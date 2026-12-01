import 'dart:typed_data';

/// A file chosen by the user or read from app storage.
final class PickedFile {
  const PickedFile(this.name, this.bytes);

  /// File name without directories (e.g. `groove.pulse`).
  final String name;
  final Uint8List bytes;

  /// Lower-case extension without the dot ('' if none).
  String get extension {
    final dot = name.lastIndexOf('.');
    return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  }
}

/// File export / import for `.pulse` (JSON) and `.wav` files.
///
/// * Web: [saveFile] triggers a browser download (`pulsebox.downloadFile`),
///   [pickFile] opens the browser file chooser (`pulsebox.pickFile`).
///   [listFiles]/[readFile] are unsupported (empty / null).
/// * Native: files live in `<documents>/Pulsebox/files/`. [saveFile] writes
///   there and returns the full path; [hasSystemPicker] is false, so the UI
///   shows [listFiles] and opens one with [readFile]. Users can also copy
///   files into that folder (Files app / Finder).
abstract interface class FileService {
  /// True when [pickFile] opens a system file chooser (web).
  bool get hasSystemPicker;

  /// Human-readable location of saved files (native folder path), or null.
  Future<String?> storageLocation();

  /// Saves [bytes] as [name]. Returns the saved path (native) or the
  /// downloaded file name (web).
  Future<String> saveFile(
    String name,
    Uint8List bytes, {
    String mime = 'application/octet-stream',
  });

  /// Opens the system chooser filtered to [extensions] (without dots).
  /// Returns null when cancelled or unsupported.
  Future<PickedFile?> pickFile({List<String> extensions = const <String>[]});

  /// File names in app storage with one of [extensions] (native only),
  /// newest first.
  Future<List<String>> listFiles({List<String> extensions = const <String>[]});

  /// Reads a file listed by [listFiles] (native only).
  Future<PickedFile?> readFile(String name);

  /// Deletes a file listed by [listFiles] (native only).
  Future<void> deleteFile(String name);
}

/// A MIDI port.
final class MidiPort {
  const MidiPort(this.id, this.name);
  final String id;
  final String name;

  @override
  String toString() => 'MidiPort($id, $name)';
}

/// A received MIDI message. [time] is a monotonic timestamp in milliseconds
/// (DOMHighResTimeStamp on the web).
final class MidiMessage {
  const MidiMessage(this.data, this.time);
  final List<int> data;
  final double time;

  int get status => data.isEmpty ? 0 : data[0];
  int get command => status & 0xF0;

  /// 0-based channel of a channel message.
  int get channel => status & 0x0F;

  @override
  String toString() => 'MidiMessage($data @ $time)';
}

/// MIDI I/O. Web: Web MIDI through `pulsebox.midi`. Native: not available
/// yet ([isSupported] false, everything is a no-op).
abstract interface class MidiService {
  bool get isSupported;
  bool get hasAccess;

  /// Asks the browser for MIDI access. Returns false when denied or
  /// unsupported.
  Future<bool> requestAccess();

  List<MidiPort> get inputs;
  List<MidiPort> get outputs;

  /// Messages received since the last poll (max 512).
  List<MidiMessage> poll();

  /// Sends [data] to [outputId] (null = all outputs).
  void send(List<int> data, {String? outputId});
}

/// Platform services bundle (created by `createPlatformServices()`).
abstract interface class PlatformServices {
  FileService get files;
  MidiService get midi;
}

/// [MidiService] for platforms without MIDI support.
final class UnsupportedMidiService implements MidiService {
  const UnsupportedMidiService();

  @override
  bool get isSupported => false;

  @override
  bool get hasAccess => false;

  @override
  Future<bool> requestAccess() async => false;

  @override
  List<MidiPort> get inputs => const <MidiPort>[];

  @override
  List<MidiPort> get outputs => const <MidiPort>[];

  @override
  List<MidiMessage> poll() => const <MidiMessage>[];

  @override
  void send(List<int> data, {String? outputId}) {}
}

/// In-memory [FileService] + optional fake MIDI (tests).
final class MemoryPlatformServices implements PlatformServices {
  MemoryPlatformServices({MidiService? midi})
    : midi = midi ?? const UnsupportedMidiService();

  @override
  final MemoryFileService files = MemoryFileService();

  @override
  final MidiService midi;
}

/// In-memory [FileService] (tests). [nextPick] is returned by [pickFile].
final class MemoryFileService implements FileService {
  final Map<String, Uint8List> saved = <String, Uint8List>{};
  PickedFile? nextPick;

  @override
  bool get hasSystemPicker => true;

  @override
  Future<String?> storageLocation() async => null;

  @override
  Future<String> saveFile(
    String name,
    Uint8List bytes, {
    String mime = 'application/octet-stream',
  }) async {
    saved[name] = bytes;
    return name;
  }

  @override
  Future<PickedFile?> pickFile({
    List<String> extensions = const <String>[],
  }) async {
    final p = nextPick;
    nextPick = null;
    return p;
  }

  @override
  Future<List<String>> listFiles({
    List<String> extensions = const <String>[],
  }) async => <String>[
    for (final n in saved.keys)
      if (extensions.isEmpty ||
          extensions.any((e) => n.toLowerCase().endsWith('.$e')))
        n,
  ];

  @override
  Future<PickedFile?> readFile(String name) async {
    final b = saved[name];
    return b == null ? null : PickedFile(name, b);
  }

  @override
  Future<void> deleteFile(String name) async {
    saved.remove(name);
  }
}
