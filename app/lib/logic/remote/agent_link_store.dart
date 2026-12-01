import 'package:flutter/foundation.dart';

import 'pcp_protocol.dart';

/// Persisted Agent Link settings.
///
/// Kept OUT of the project (`GlobalSettings`) on purpose: the project is
/// exported/shared as a `.pulse` file and must not carry the pairing token,
/// and connecting is a per-device choice.
@immutable
final class AgentLinkConfig {
  const AgentLinkConfig({
    this.enabled = false,
    this.url = pcpDefaultUrl,
    this.token = '',
  });

  final bool enabled;
  final String url;
  final String token;

  AgentLinkConfig copyWith({bool? enabled, String? url, String? token}) =>
      AgentLinkConfig(
        enabled: enabled ?? this.enabled,
        url: url ?? this.url,
        token: token ?? this.token,
      );

  Map<String, Object?> toJson() => <String, Object?>{
    'version': 1,
    'enabled': enabled,
    'url': url,
    'token': token,
  };

  /// Lenient: wrong types fall back to the defaults.
  factory AgentLinkConfig.fromJson(Map<String, Object?> json) {
    final enabled = json['enabled'];
    final url = json['url'];
    final token = json['token'];
    return AgentLinkConfig(
      enabled: enabled is bool && enabled,
      url: url is String && url.trim().isNotEmpty ? url.trim() : pcpDefaultUrl,
      token: token is String ? token : '',
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AgentLinkConfig &&
      other.enabled == enabled &&
      other.url == url &&
      other.token == token;

  @override
  int get hashCode => Object.hash(enabled, url, token);
}

/// Storage for [AgentLinkConfig]. Platform implementations:
/// `agent_link_store_io.dart` (JSON file next to the project) and
/// `agent_link_store_web.dart` (localStorage).
abstract interface class AgentLinkStore {
  /// The saved config, or null when nothing was saved (or it is unreadable).
  Future<AgentLinkConfig?> load();

  Future<void> save(AgentLinkConfig config);
}

/// In-memory store (tests, and the default for `Groovebox(session)`).
final class MemoryAgentLinkStore implements AgentLinkStore {
  MemoryAgentLinkStore([this.config]);

  AgentLinkConfig? config;
  int saves = 0;

  @override
  Future<AgentLinkConfig?> load() async => config;

  @override
  Future<void> save(AgentLinkConfig config) async {
    this.config = config;
    saves++;
  }
}
