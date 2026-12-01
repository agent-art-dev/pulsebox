import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import '../models/models.dart';
import 'project_repository_base.dart';

// ---------------------------------------------------------------------------
// JS bindings (dart:js_interop only)
// ---------------------------------------------------------------------------

/// `globalThis.localStorage`. Reading it can throw (e.g. a SecurityError
/// when site data is blocked); that surfaces as "storage unavailable".
@JS('localStorage')
external _Storage? get _localStorage;

/// The subset of the DOM `Storage` interface used here.
extension type _Storage._(JSObject _obj) implements JSObject {
  external String? getItem(String key);
  external void setItem(String key, String value);
  external void removeItem(String key);
}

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
  external _IDBObjectStore createObjectStore(String name);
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
  external _IDBRequest getAll();
  external _IDBRequest getAllKeys();
  external _IDBRequest clear();
}

@JS('requestIdleCallback')
external JSAny? get _requestIdleCallbackRef;

@JS('requestIdleCallback')
external int _requestIdleCallback(JSFunction cb, _IdleOptions options);

@JS('setTimeout')
external int _setTimeout(JSFunction cb, int ms);

extension type _IdleOptions._(JSObject _obj) implements JSObject {
  external factory _IdleOptions({int timeout});
}

extension type _IdleDeadline._(JSObject _obj) implements JSObject {
  external double timeRemaining();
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

Future<void> _transactionDone(_IDBTransaction tx) {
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

/// Next idle period: resolves with the milliseconds left in it (setTimeout
/// fallback where `requestIdleCallback` is missing, e.g. Safari).
Future<double Function()> _idle() {
  final c = Completer<double Function()>();
  if (_requestIdleCallbackRef != null) {
    _requestIdleCallback(
      ((_IdleDeadline d) => c.complete(() => d.timeRemaining())).toJS,
      _IdleOptions(timeout: 500),
    );
  } else {
    final start = DateTime.now();
    _setTimeout(
      (() => c.complete(
        () => 8.0 - DateTime.now().difference(start).inMilliseconds,
      )).toJS,
      0,
    );
  }
  return c.future;
}

// ---------------------------------------------------------------------------
// Repository
// ---------------------------------------------------------------------------

/// Web implementation of `ProjectRepository`: **IndexedDB**, one object
/// store, one key per pattern / song plus `global` and `recordings`
/// ([ProjectKeys]). A save encodes only the changed keys, one at a time in
/// idle callbacks, and writes them in one asynchronous transaction.
///
/// The old `localStorage` project (v2 key, or v1) is migrated once on the
/// first load and removed after it was written to IndexedDB. Where
/// IndexedDB is unavailable, the whole project goes to `localStorage` (old
/// behaviour).
class ProjectRepository extends ProjectRepositoryBase {
  ProjectRepository({
    this.storageKey = defaultStorageKey,
    this.databaseName = defaultDatabaseName,
    super.debounce = ProjectRepositoryBase.defaultDebounce,
  });

  static const String defaultStorageKey = 'pulsebox.project.v2';
  static const String legacyStorageKey = 'pulsebox.project.v1';
  static const String defaultDatabaseName = 'pulsebox';
  static const String storeName = 'project';

  /// Kept for API parity with the dart:io implementation.
  static const String folderName = 'Pulsebox';
  static const String fileName = 'project.json';

  final String storageKey;
  final String databaseName;

  _IDBDatabase? _db;
  bool _migrateLocal = false;

  _Storage get _storage {
    final storage = _localStorage;
    if (storage == null) {
      throw StateError('window.localStorage is not available');
    }
    return storage;
  }

  @override
  Future<void> openStorage() async {
    if (_db != null) return;
    final factory = _indexedDB;
    if (factory != null) {
      try {
        final req = factory.open(databaseName, 1);
        req.onupgradeneeded = ((JSAny? _) {
          final db = req.result as _IDBDatabase;
          if (!db.objectStoreNames.contains(storeName)) {
            db.createObjectStore(storeName);
          }
        }).toJS;
        _db = (await _request(req)) as _IDBDatabase?;
        return;
      } on Object {
        _db = null; // e.g. private mode: fall back to localStorage
      }
    }
    _storage;
  }

  // ---- localStorage primitives (fallback + migration) ----

  @override
  Future<String?> readText() async => _storage.getItem(storageKey);

  @override
  Future<String?> readLegacyText() async =>
      storageKey == defaultStorageKey ? _storage.getItem(legacyStorageKey) : null;

  /// A QuotaExceededError is reported via `lastSaveError`.
  @override
  Future<void> writeText(String text) async =>
      _storage.setItem(storageKey, text);

  // ---- keyed (IndexedDB) ----

  @override
  Future<Map<String, Object?>?> readProjectJson() async {
    final db = _db;
    if (db == null) return super.readProjectJson();
    final tx = db.transaction(storeName.toJS, 'readonly');
    final store = tx.objectStore(storeName);
    final keys = (await _request(store.getAllKeys())) as JSArray<JSAny?>?;
    final values = (await _request(store.getAll())) as JSArray<JSAny?>?;
    final k = keys?.toDart ?? const <JSAny?>[];
    final v = values?.toDart ?? const <JSAny?>[];
    if (k.isEmpty) {
      // First start with IndexedDB: migrate the localStorage project once.
      String? text;
      try {
        text = await readText() ?? await readLegacyText();
      } on Object {
        text = null;
      }
      if (text == null) return null;
      _migrateLocal = true;
      return decodeJsonObject(text);
    }
    final entries = <String, Object?>{};
    for (var i = 0; i < k.length && i < v.length; i++) {
      final key = (k[i] as JSString?)?.toDart;
      final value = (v[i] as JSString?)?.toDart;
      if (key == null || value == null) continue;
      entries[key] = jsonDecode(value);
    }
    final json = ProjectKeys.assemble(entries);
    if (json == null) throw const FormatException('no global entry');
    return json;
  }

  @override
  bool didLoad(Project project, {required bool migrated}) =>
      !migrated && !_migrateLocal && _db != null;

  @override
  Future<int> writeDelta(Project project, ProjectDelta delta) async {
    final db = _db;
    if (db == null) return super.writeDelta(project, delta);
    // Encode the dirty keys in idle slices (one key at least per slice).
    final keys = delta.keys();
    final values = <String>[];
    var deadline = await _idle();
    for (var i = 0; i < keys.length; i++) {
      if (i > 0 && deadline() < 2) deadline = await _idle();
      values.add(jsonEncode(ProjectKeys.valueOf(project, keys[i])));
    }
    final tx = db.transaction(storeName.toJS, 'readwrite');
    final store = tx.objectStore(storeName);
    for (var i = 0; i < keys.length; i++) {
      store.put(values[i].toJS, keys[i].toJS);
    }
    await _transactionDone(tx);
    if (_migrateLocal) {
      _migrateLocal = false;
      try {
        _storage
          ..removeItem(storageKey)
          ..removeItem(legacyStorageKey);
      } on Object {
        // Best effort.
      }
    }
    return keys.length;
  }

  @override
  Future<void> quarantine() async {
    final db = _db;
    if (db != null) {
      final tx = db.transaction(storeName.toJS, 'readwrite');
      tx.objectStore(storeName).clear();
      await _transactionDone(tx);
      return;
    }
    final storage = _storage;
    final text = storage.getItem(storageKey);
    if (text == null) return;
    final stamp = DateTime.now().millisecondsSinceEpoch;
    try {
      storage.setItem('$storageKey.corrupt-$stamp', text);
    } on Object {
      // Quota: drop the corrupt copy.
    } finally {
      storage.removeItem(storageKey);
    }
  }
}
