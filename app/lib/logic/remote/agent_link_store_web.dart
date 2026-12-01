import 'dart:convert';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';

import 'agent_link_store.dart';

@JS('localStorage')
external _Storage? get _localStorage;

extension type _Storage._(JSObject _obj) implements JSObject {
  external String? getItem(String key);
  external void setItem(String key, String value);
}

/// Web store: `window.localStorage['pulsebox.agentLink.v1']`.
AgentLinkStore createAgentLinkStore() => const LocalStorageAgentLinkStore();

final class LocalStorageAgentLinkStore implements AgentLinkStore {
  const LocalStorageAgentLinkStore({this.key = 'pulsebox.agentLink.v1'});

  final String key;

  @override
  Future<AgentLinkConfig?> load() async {
    try {
      final text = _localStorage?.getItem(key);
      if (text == null) return null;
      final decoded = jsonDecode(text);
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
  Future<void> save(AgentLinkConfig config) async {
    try {
      _localStorage?.setItem(key, jsonEncode(config.toJson()));
    } on Object catch (e) {
      debugPrint('AgentLinkStore: save failed: $e');
    }
  }
}
