import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../platform/documents_dir.dart';
import 'ui_prefs_store.dart';

/// Native: `<documents>/Pulsebox/ui_prefs.json` (next to the project file).
UiPrefsStore createUiPrefsStore({
  Future<String> Function()? documentsDirectory,
}) => _FileUiPrefsStore(documentsDirectory ?? documentsDirectoryPath);

final class _FileUiPrefsStore implements UiPrefsStore {
  _FileUiPrefsStore(this._documents);

  final Future<String> Function() _documents;
  Future<void> _lastWrite = Future<void>.value();

  Future<File> _file() async {
    final sep = Platform.pathSeparator;
    final dir = Directory('${await _documents()}${sep}Pulsebox');
    if (!dir.existsSync()) await dir.create(recursive: true);
    return File('${dir.path}${sep}ui_prefs.json');
  }

  @override
  Future<Map<String, Object?>?> load() async {
    try {
      final file = await _file();
      if (!file.existsSync()) return null;
      final decoded = jsonDecode(await file.readAsString());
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
  Future<void> save(Map<String, Object?> data) {
    _lastWrite = _lastWrite.then((_) async {
      try {
        final file = await _file();
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(jsonEncode(data), flush: true);
        await tmp.rename(file.path);
      } on Object catch (e) {
        debugPrint('UiPrefsStore: save failed: $e');
      }
    });
    return _lastWrite;
  }
}
