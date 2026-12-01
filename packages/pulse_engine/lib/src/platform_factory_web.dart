// Web platform services on top of window.pulsebox (downloadFile, pickFile,
// midi.*), contract: docs/WEB.md "v2-Vertrag".

import 'dart:js_interop';
import 'dart:typed_data';

import 'platform_services.dart';
import 'web_pulse_engine.dart'
    show JsMidi, JsMidiMessage, JsMidiPort, pulseboxBridgeOrNull;

/// Creates the platform services ([documentsDirectory] is ignored).
PlatformServices createPlatformServices({
  Future<String> Function()? documentsDirectory,
}) => _WebPlatformServices();

final class _WebPlatformServices implements PlatformServices {
  @override
  final FileService files = _WebFileService();

  @override
  final MidiService midi = _WebMidiService();
}

String _mimeFor(String name) {
  final n = name.toLowerCase();
  if (n.endsWith('.wav')) return 'audio/wav';
  if (n.endsWith('.pulse') || n.endsWith('.json')) return 'application/json';
  return 'application/octet-stream';
}

final class _WebFileService implements FileService {
  @override
  bool get hasSystemPicker => pulseboxBridgeOrNull != null;

  @override
  Future<String?> storageLocation() async => null;

  @override
  Future<String> saveFile(
    String name,
    Uint8List bytes, {
    String mime = 'application/octet-stream',
  }) async {
    final js = pulseboxBridgeOrNull;
    if (js == null) throw StateError('window.pulsebox is missing');
    final type = mime == 'application/octet-stream' ? _mimeFor(name) : mime;
    js.downloadFile(name, bytes.toJS, type);
    return name;
  }

  @override
  Future<PickedFile?> pickFile({
    List<String> extensions = const <String>[],
  }) async {
    final js = pulseboxBridgeOrNull;
    if (js == null) return null;
    final accept = extensions.map((e) => '.$e').join(',');
    final picked = await js.pickFile(accept).toDart;
    if (picked == null) return null;
    final bytes = picked.bytes;
    if (bytes == null) return null;
    return PickedFile(picked.name ?? 'file', bytes.toDart);
  }

  @override
  Future<List<String>> listFiles({
    List<String> extensions = const <String>[],
  }) async => const <String>[];

  @override
  Future<PickedFile?> readFile(String name) async => null;

  @override
  Future<void> deleteFile(String name) async {}
}

final class _WebMidiService implements MidiService {
  bool _access = false;

  JsMidi? get _midi => pulseboxBridgeOrNull?.midi;

  @override
  bool get isSupported => _midi != null;

  @override
  bool get hasAccess => _access;

  @override
  Future<bool> requestAccess() async {
    final m = _midi;
    if (m == null) return false;
    try {
      final ok = await m.requestAccess().toDart;
      _access = ok?.toDart ?? false;
    } on Object {
      _access = false;
    }
    return _access;
  }

  static List<MidiPort> _ports(JSArray<JsMidiPort>? a) => <MidiPort>[
    if (a != null)
      for (final p in a.toDart) MidiPort(p.id ?? '', p.name ?? p.id ?? ''),
  ];

  @override
  List<MidiPort> get inputs => _access ? _ports(_midi?.inputs) : const [];

  @override
  List<MidiPort> get outputs => _access ? _ports(_midi?.outputs) : const [];

  @override
  List<MidiMessage> poll() {
    if (!_access) return const <MidiMessage>[];
    JSArray<JsMidiMessage>? raw;
    try {
      raw = _midi?.poll();
    } on Object {
      return const <MidiMessage>[];
    }
    if (raw == null) return const <MidiMessage>[];
    return <MidiMessage>[
      for (final m in raw.toDart)
        MidiMessage(
          <int>[
            for (final b in m.data?.toDart ?? const <JSNumber>[])
              b.toDartDouble.round() & 0xFF,
          ],
          m.time ?? 0,
        ),
    ];
  }

  @override
  void send(List<int> data, {String? outputId}) {
    if (!_access) return;
    try {
      _midi?.send(outputId, <JSNumber>[for (final b in data) b.toJS].toJS);
    } on Object {
      // Port disappeared; ignore.
    }
  }
}
