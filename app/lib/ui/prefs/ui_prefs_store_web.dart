import 'dart:convert';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';

import 'ui_prefs_store.dart';

@JS('localStorage')
external _Storage? get _localStorage;

extension type _Storage._(JSObject _obj) implements JSObject {
  external String? getItem(String key);
  external void setItem(String key, String value);
}

/// Web: `window.localStorage['pulsebox.ui.v1']`.
UiPrefsStore createUiPrefsStore() => const _LocalStorageUiPrefsStore();

final class _LocalStorageUiPrefsStore implements UiPrefsStore {
  const _LocalStorageUiPrefsStore();

  static const String _key = 'pulsebox.ui.v1';

  @override
  Future<Map<String, Object?>?> load() async {
    try {
      final text = _localStorage?.getItem(_key);
      if (text == null) return null;
      final decoded = jsonDecode(text);
      if (decoded is! Map<Object?, Object?>) return null;
      return <String, Object?>{
        for (final e in decoded.entries) e.key.toString(): e.value,
      };
    } on Object catch (e) {
      debugPrint('UiPrefsStore: load failed: $e');
      return null;
    }
  }

  @override
  Future<void> save(Map<String, Object?> data) async {
    try {
      _localStorage?.setItem(_key, jsonEncode(data));
    } on Object catch (e) {
      debugPrint('UiPrefsStore: save failed: $e');
    }
  }
}
