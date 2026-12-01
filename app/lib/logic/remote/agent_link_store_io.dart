import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../platform/documents_dir.dart';
import 'agent_link_store.dart';

/// Native store: `<documents>/Pulsebox/agent_link.json` (next to the
/// project file). [documentsDirectory] is injectable for tests.
AgentLinkStore createAgentLinkStore({
  Future<String> Function()? documentsDirectory,
}) => FileAgentLinkStore(documentsDirectory ?? documentsDirectoryPath);

final class FileAgentLinkStore implements AgentLinkStore {
  FileAgentLinkStore(this._documents);

  static const String folderName = 'Pulsebox';
  static const String fileName = 'agent_link.json';

  final Future<String> Function() _documents;
  Future<void> _lastWrite = Future<void>.value();

  Future<File> _file() async {
    final sep = Platform.pathSeparator;
    final dir = Directory('${await _documents()}$sep$folderName');
    if (!dir.existsSync()) await dir.create(recursive: true);
    return File('${dir.path}$sep$fileName');
  }

  @override
  Future<AgentLinkConfig?> load() async {
    try {
      final file = await _file();
      if (!file.existsSync()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<Object?, Object?>) return null;
      return AgentLinkConfig.fromJson(<String, Object?>{
        for (final e in decoded.entries) e.key.toString(): e.value,
      });
    } on Object catch (e) {
      debugPrint('AgentLinkStore: load failed: $e');
      return null;
    }
  }

  @override
  Future<void> save(AgentLinkConfig config) {
    _lastWrite = _lastWrite.then((_) async {
      try {
        final file = await _file();
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(jsonEncode(config.toJson()), flush: true);
        await tmp.rename(file.path);
      } on Object catch (e) {
        debugPrint('AgentLinkStore: save failed: $e');
      }
    });
    return _lastWrite;
  }
}
