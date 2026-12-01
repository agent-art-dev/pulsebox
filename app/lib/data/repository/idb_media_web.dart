import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:pulse_engine/pulse_engine.dart';

// IndexedDB database `pulsebox_media` for audio blobs (samples, recordings).
// Separate from the project database (`pulsebox`) so neither needs a schema
// upgrade of the other. Audio is stored as `{data: Float32Array (interleaved),
// channels, sampleRate}` (structured clone, no encoding).

@JS('indexedDB')
external _IDBFactory? get _indexedDB;

extension type _IDBFactory._(JSObject _obj) implements JSObject {
  external _IDBRequest open(String name, int version);
}

extension type _IDBRequest._(JSObject _obj) implements JSObject {
  external JSAny? get result;
  external JSAny? get error;
  external set onsuccess(JSFunction? f);
  external set onerror(JSFunction? f);
  external set onupgradeneeded(JSFunction? f);
}

extension type _IDBDatabase._(JSObject _obj) implements JSObject {
  external _IDBTransaction transaction(JSAny storeNames, String mode);
  external JSObject createObjectStore(String name);
  external _DOMStringList get objectStoreNames;
}

extension type _DOMStringList._(JSObject _obj) implements JSObject {
  external bool contains(String name);
}

extension type _IDBTransaction._(JSObject _obj) implements JSObject {
  external _IDBObjectStore objectStore(String name);
  external JSAny? get error;
  external set oncomplete(JSFunction? f);
  external set onerror(JSFunction? f);
  external set onabort(JSFunction? f);
}

extension type _IDBObjectStore._(JSObject _obj) implements JSObject {
  external _IDBRequest put(JSAny? value, JSAny key);
  external _IDBRequest get(JSAny key);
  external _IDBRequest delete(JSAny key);
  external _IDBRequest getAll();
  external _IDBRequest clear();
}

/// `{data, channels, sampleRate}` as stored.
extension type _AudioRecord._(JSObject _obj) implements JSObject {
  external factory _AudioRecord({
    JSFloat32Array data,
    int channels,
    int sampleRate,
  });
  external JSFloat32Array? get data;
  external double? get channels;
  external double? get sampleRate;
}

Future<JSAny?> _request(_IDBRequest r) {
  final c = Completer<JSAny?>();
  r.onsuccess = ((JSAny? _) {
    if (!c.isCompleted) c.complete(r.result);
  }).toJS;
  r.onerror = ((JSAny? _) {
    if (!c.isCompleted) c.completeError(StateError('IndexedDB: ${r.error}'));
  }).toJS;
  return c.future;
}

Future<void> _done(_IDBTransaction tx) {
  final c = Completer<void>();
  tx.oncomplete = ((JSAny? _) {
    if (!c.isCompleted) c.complete();
  }).toJS;
  void fail(JSAny? _) {
    if (!c.isCompleted) c.completeError(StateError('IndexedDB: ${tx.error}'));
  }

  tx.onerror = fail.toJS;
  tx.onabort = fail.toJS;
  return c.future;
}

/// The media database (opened lazily; null when IndexedDB is unavailable,
/// e.g. some private modes).
final class MediaDb {
  MediaDb._();

  static final MediaDb instance = MediaDb._();

  static const String name = 'pulsebox_media';
  static const String samples = 'samples';
  static const String recordings = 'recordings';
  static const String recordingMeta = 'recording_meta';
  static const List<String> _stores = <String>[samples, recordings, recordingMeta];

  Future<_IDBDatabase?>? _db;

  Future<_IDBDatabase?> _open() => _db ??= () async {
    final factory = _indexedDB;
    if (factory == null) return null;
    try {
      final req = factory.open(name, 1);
      req.onupgradeneeded = ((JSAny? _) {
        final db = req.result as _IDBDatabase;
        for (final s in _stores) {
          if (!db.objectStoreNames.contains(s)) db.createObjectStore(s);
        }
      }).toJS;
      return (await _request(req)) as _IDBDatabase?;
    } on Object {
      return null;
    }
  }();

  Future<bool> get available async => (await _open()) != null;

  Future<_IDBObjectStore?> _store(String store, String mode, List<_IDBTransaction> tx) async {
    final db = await _open();
    if (db == null) return null;
    final t = db.transaction(store.toJS, mode);
    tx.add(t);
    return t.objectStore(store);
  }

  Future<void> putAudio(String store, String key, SampleBuffer audio) async {
    final tx = <_IDBTransaction>[];
    final s = await _store(store, 'readwrite', tx);
    if (s == null) throw StateError('IndexedDB unavailable');
    s.put(
      _AudioRecord(
        data: audio.data.toJS,
        channels: audio.channels,
        sampleRate: audio.sampleRate,
      ),
      key.toJS,
    );
    await _done(tx.single);
  }

  Future<SampleBuffer?> getAudio(String store, String key) async {
    final tx = <_IDBTransaction>[];
    final s = await _store(store, 'readonly', tx);
    if (s == null) return null;
    final raw = await _request(s.get(key.toJS));
    if (raw == null || !raw.isA<JSObject>()) return null;
    final r = raw as _AudioRecord;
    final data = r.data;
    if (data == null) return null;
    final ch = (r.channels ?? 1).round() == 2 ? 2 : 1;
    final Float32List list = data.toDart;
    return SampleBuffer(
      data: list,
      channels: ch,
      sampleRate: (r.sampleRate ?? 48000).round(),
    );
  }

  Future<void> putString(String store, String key, String value) async {
    final tx = <_IDBTransaction>[];
    final s = await _store(store, 'readwrite', tx);
    if (s == null) throw StateError('IndexedDB unavailable');
    s.put(value.toJS, key.toJS);
    await _done(tx.single);
  }

  Future<List<String>> allStrings(String store) async {
    final tx = <_IDBTransaction>[];
    final s = await _store(store, 'readonly', tx);
    if (s == null) return const <String>[];
    final raw = (await _request(s.getAll())) as JSArray<JSAny?>?;
    return <String>[
      for (final v in raw?.toDart ?? const <JSAny?>[])
        if (v != null && v.isA<JSString>()) (v as JSString).toDart,
    ];
  }

  Future<void> delete(String store, String key) async {
    final tx = <_IDBTransaction>[];
    final s = await _store(store, 'readwrite', tx);
    if (s == null) return;
    s.delete(key.toJS);
    await _done(tx.single);
  }

  Future<void> clear(String store) async {
    final tx = <_IDBTransaction>[];
    final s = await _store(store, 'readwrite', tx);
    if (s == null) return;
    s.clear();
    await _done(tx.single);
  }
}
