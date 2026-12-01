import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pulse_engine/pulse_engine.dart';
import 'package:pulsebox/logic/remote/agent_link_controller.dart';
import 'package:pulsebox/logic/remote/agent_link_store.dart';
import 'package:pulsebox/logic/remote/pcp_protocol.dart';

import '../test_rig.dart';
import 'fake_pcp_server.dart';

void main() {
  late TestRig rig;
  late FakePcpServer server;
  late MemoryAgentLinkStore store;
  late AgentLinkController link;
  final extra = <AgentLinkController>[];

  AgentLinkController makeLink({
    AgentLinkStore? withStore,
    int maxMessageChars = pcpMaxMessageChars,
  }) => AgentLinkController(
    rig.gb,
    store: withStore ?? store,
    initialBackoff: const Duration(milliseconds: 50),
    maxBackoff: const Duration(milliseconds: 400),
    stateInterval: const Duration(milliseconds: 100),
    projectInterval: const Duration(milliseconds: 50),
    maxMessageChars: maxMessageChars,
  );

  Future<void> connect([AgentLinkController? c]) async {
    final l = c ?? link;
    l.setUrl(server.url);
    l.setEnabled(true);
    await waitFor(
      () => l.status == AgentLinkStatus.connected,
      reason: 'connected (${l.status}, ${l.lastError})',
    );
  }

  Map<String, Object?> errorOf(Map<String, Object?> response) {
    expect(response['result'], isNull, reason: 'expected an error: $response');
    return (response['error']! as Map<Object?, Object?>).cast<String, Object?>();
  }

  setUpAll(() {
    // Make sure no test binding replaced the real HttpClient.
    HttpOverrides.global = null;
  });

  setUp(() async {
    rig = TestRig();
    server = FakePcpServer();
    await server.start();
    store = MemoryAgentLinkStore();
    link = makeLink();
  });

  tearDown(() async {
    link.dispose();
    for (final l in extra) {
      l.dispose();
    }
    extra.clear();
    await server.stop();
    rig.dispose();
  });

  group('API & persistence', () {
    test('groovebox exposes agentLink with defaults', () {
      final a = rig.gb.agentLink;
      expect(a.enabled, isFalse);
      expect(a.url, 'ws://127.0.0.1:47800/pcp');
      expect(a.token, '');
      expect(a.status, AgentLinkStatus.off);
      expect(a.lastError, isNull);
      expect(a.serverName, isNull);
      expect(a.activity.value, isNull);
    });

    test('setters notify and persist enabled/url/token', () async {
      var notified = 0;
      link.addListener(() => notified++);
      link.setToken('abc');
      link.setUrl(server.url);
      await Future<void>.delayed(Duration.zero);
      expect(notified, greaterThanOrEqualTo(2));
      expect(
        store.config,
        AgentLinkConfig(url: server.url, token: 'abc'),
      );
      link.setEnabled(true);
      await waitFor(() => link.status == AgentLinkStatus.connected);
      expect(store.config!.enabled, isTrue);
      link.setEnabled(false);
      expect(link.status, AgentLinkStatus.off);
      expect(store.config!.enabled, isFalse);
    });

    test('stored config is restored and auto-connects', () async {
      final restored = makeLink(
        withStore: MemoryAgentLinkStore(
          AgentLinkConfig(enabled: true, url: server.url),
        ),
      );
      extra.add(restored);
      await waitFor(() => restored.status == AgentLinkStatus.connected);
      expect(restored.enabled, isTrue);
      expect(restored.url, server.url);
    });

    test('invalid URL: error, no connection attempt', () async {
      link.setUrl('http://example.com/pcp');
      link.setEnabled(true);
      expect(link.status, AgentLinkStatus.error);
      expect(link.lastError, contains('Invalid URL'));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(server.connections, 0);
    });

    test('config JSON round trip is lenient', () {
      const c = AgentLinkConfig(enabled: true, url: 'ws://localhost:1/x', token: 't');
      expect(AgentLinkConfig.fromJson(c.toJson()), c);
      expect(
        AgentLinkConfig.fromJson(<String, Object?>{'enabled': 'yes', 'url': 3}),
        const AgentLinkConfig(),
      );
    });
  });

  group('handshake', () {
    test('hello carries app info; status, serverName, messages', () async {
      await connect();
      final hello = server.hellos.single;
      expect(hello['app'], 'pulsebox');
      expect(hello['schemaVersion'], 3);
      expect(hello['version'], pulseboxAppVersion);
      expect(hello['platform'], Platform.operatingSystem);
      expect(hello.containsKey('token'), isFalse);
      expect(link.serverName, 'fake-mcp 9.9.9');
      expect(link.lastError, isNull);
      expect(link.activity.value, contains('connected'));
      expect(rig.session.message.value, contains('Agent Link connected'));
    });

    test('pairing token is sent', () async {
      await server.stop();
      server = FakePcpServer(token: 's3cret');
      await server.start();
      link.setToken('s3cret');
      await connect();
      expect(server.hellos.single['token'], 's3cret');
    });

    test('wrong token: error status, keeps retrying', () async {
      await server.stop();
      server = FakePcpServer(token: 's3cret');
      await server.start();
      link.setToken('wrong');
      link.setUrl(server.url);
      link.setEnabled(true);
      await waitFor(() => link.status == AgentLinkStatus.error);
      expect(link.lastError, contains('token'));
      await waitFor(() => server.helloAttempts.length >= 2, reason: 'retry');
      expect(server.hellos, isEmpty);
      // Fixing the token connects.
      link.setToken('s3cret');
      await waitFor(() => link.status == AgentLinkStatus.connected);
    });
  });

  group('methods', () {
    setUp(() => connect());

    test('session.getState', () async {
      rig.gb.patterns.select(4);
      rig.gb.partEditor.selectPart(3);
      final r = await server.result('session.getState');
      expect(r['playing'], isFalse);
      expect(r['patternIndex'], 4);
      expect(r['step'], -1);
      expect(r['bpm'], rig.session.pattern.bpm);
      expect(r['selectedPart'], 3);
      expect(r['schemaVersion'], 3);
    });

    test('tables.get', () async {
      final r = await server.result('tables.get');
      expect(r.keys, containsAll(PeTable.values.map((t) => t.name)));
      final osc = r['osc']! as List<Object?>;
      expect(osc.length, rig.session.tables.osc.length);
      final first = (osc.first! as Map<Object?, Object?>).cast<String, Object?>();
      expect(first['name'], rig.session.tables.osc.first.name);
      expect(first['category'], rig.session.tables.osc.first.category);
    });

    test('project.get', () async {
      final r = await server.result('project.get');
      expect(r, normalize(rig.session.project.toJson()));
      expect((r['patterns']! as List<Object?>).length, 256);
      expect(link.activity.value, 'Agent read the project');
    });

    test('pattern.get', () async {
      rig.session.updatePattern(2, (p) => p.copyWith(name: 'Techno', bpm: 132));
      final r = await server.result('pattern.get', <String, Object?>{'index': 2});
      expect(r, normalize(rig.session.patternAt(2).toJson()));
      expect(r['bpm'], 132);
      expect(link.activity.value, 'Agent read pattern 3 (Techno)');
    });

    test('pattern.put: one undo step, pattern equals sent JSON', () async {
      final original = normalize(rig.session.patternAt(2).toJson());
      final sent = normalize(
        rig.session
            .patternAt(0)
            .copyWith(name: 'Deep House', bpm: 124, lengthBars: 2, swing: 0.2)
            .toJson(),
      )! as Map<String, Object?>;
      expect(rig.session.canUndo, isFalse);
      final r = await server.result('pattern.put', <String, Object?>{
        'index': 2,
        'pattern': sent,
        'select': true,
        'commit': 'now',
        'undoLabel': 'Agent: deep house',
      });
      expect(r['ok'], isTrue);
      expect(r['selected'], isTrue);
      expect(rig.session.currentPatternIndex, 2);
      expect(normalize(rig.session.patternAt(2).toJson()), sent);
      expect(rig.engine.active.global(GlobalParam.bpm), 124);
      expect(rig.session.undoLabel, 'Agent: deep house');
      expect(link.activity.value, 'Agent replaced pattern 3 (Deep House)');
      expect(rig.session.message.value, 'Agent replaced pattern 3 (Deep House)');

      rig.session.undo();
      expect(rig.session.canUndo, isFalse, reason: 'exactly one undo step');
      expect(normalize(rig.session.patternAt(2).toJson()), original);
    });

    test('pattern.put while playing commits at loop end', () async {
      rig.gb.transport.play();
      rig.stepTo(0);
      final sent = normalize(
        rig.session.pattern.copyWith(name: 'Next', bpm: 150).toJson(),
      );
      final r = await server.result('pattern.put', <String, Object?>{
        'index': rig.session.currentPatternIndex,
        'pattern': sent,
        'commit': 'loopEnd',
      });
      expect(r['queued'], isTrue);
      expect(rig.session.undoLabel, 'Agent edit');
      expect(rig.engine.active.global(GlobalParam.bpm), 120);
      rig.completeLoop();
      expect(rig.engine.active.global(GlobalParam.bpm), 150);
    });

    test('pattern.select now / loopEnd', () async {
      await server.result('pattern.select', <String, Object?>{
        'index': 7,
        'commit': 'now',
      });
      expect(rig.session.currentPatternIndex, 7);
      expect(rig.session.playingPatternIndex.value, 7);

      rig.gb.transport.play();
      rig.stepTo(0);
      final r = await server.result('pattern.select', <String, Object?>{
        'index': 9,
      });
      expect(r['queued'], isTrue);
      expect(rig.session.currentPatternIndex, 9);
      expect(rig.session.queuedPatternIndex.value, 9);
      expect(link.activity.value, contains('Agent selected pattern 10'));
    });

    test('transport.play / transport.stop', () async {
      await server.result('transport.play');
      expect(rig.session.isPlaying, isTrue);
      expect(rig.engine.isPlaying, isTrue);
      expect(link.activity.value, 'Agent started playback');
      await server.result('transport.stop');
      expect(rig.session.isPlaying, isFalse);
      expect(rig.engine.isPlaying, isFalse);
      expect(link.activity.value, 'Agent stopped playback');
    });

    test('notes.play: note on now, off after durationMs, not recorded', () async {
      await server.result('notes.play', <String, Object?>{
        'part': 9,
        'notes': <int>[60, 64],
        'velocity': 0.5,
        'durationMs': 60,
      });
      expect(rig.engine.heldNotes, containsAll(<(int, int)>[(9, 60), (9, 64)]));
      final on = rig.engine.commandsNamed('pe_note_on').last;
      expect(on.args[2], 0.5);
      await waitFor(() => rig.engine.heldNotes.isEmpty, reason: 'note off');
      expect(rig.session.canUndo, isFalse);
      expect(link.activity.value, startsWith('Agent played C'));
    });

    test('part.select', () async {
      await server.result('part.select', <String, Object?>{'part': 5});
      expect(rig.session.selectedPart, 5);
      expect(link.activity.value, startsWith('Agent selected part 6'));
    });

    test('invalid params and unknown methods', () async {
      Future<Map<String, Object?>> err(String m, [Object? p]) async =>
          errorOf(await server.request(m, p));

      var e = await err('foo.bar');
      expect(e['code'], -32601);

      e = await err('pattern.get', <String, Object?>{'index': 256});
      expect(e['code'], -32602);
      expect((e['data']! as Map<Object?, Object?>)['field'], 'index');

      e = await err('pattern.get');
      expect(e['code'], -32602);

      e = await err('pattern.get', <Object?>[1, 2]);
      expect(e['code'], -32602);
      expect((e['data']! as Map<Object?, Object?>)['field'], 'params');

      e = await err('pattern.put', <String, Object?>{'index': 0, 'pattern': 'x'});
      expect(e['code'], -32602);
      expect((e['data']! as Map<Object?, Object?>)['field'], 'pattern');

      e = await err('pattern.put', <String, Object?>{
        'index': 0,
        'pattern': <String, Object?>{'bpm': 999},
      });
      expect(e['code'], -32602);
      expect((e['data']! as Map<Object?, Object?>)['field'], 'pattern.bpm');

      e = await err('pattern.put', <String, Object?>{
        'index': 0,
        'pattern': <String, Object?>{'scale': 'klingon'},
      });
      expect((e['data']! as Map<Object?, Object?>)['field'], 'pattern.scale');

      e = await err('pattern.put', <String, Object?>{
        'index': 0,
        'pattern': <String, Object?>{},
        'commit': 'later',
      });
      expect((e['data']! as Map<Object?, Object?>)['field'], 'commit');

      e = await err('notes.play', <String, Object?>{
        'part': 0,
        'notes': <int>[200],
      });
      expect((e['data']! as Map<Object?, Object?>)['field'], 'notes[0]');

      e = await err('part.select', <String, Object?>{'part': 16});
      expect(e['code'], -32602);

      expect(rig.session.canUndo, isFalse, reason: 'nothing was changed');
      expect(link.status, AgentLinkStatus.connected);
    });

    test('malformed JSON gets a -32700 reply, link stays up', () async {
      server.sendRaw('{not json');
      await waitFor(() => server.orphanResponses.isNotEmpty);
      final e = errorOf(server.orphanResponses.single);
      expect(e['code'], -32700);
      expect(server.orphanResponses.single['id'], isNull);
      expect(link.status, AgentLinkStatus.connected);
      final r = await server.result('session.getState');
      expect(r['schemaVersion'], 3);
    });
  });

  group('notifications', () {
    setUp(() => connect());

    test('project.changed on user edits, not for agent edits (echo)', () async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(server.notificationsNamed('project.changed'), isEmpty);

      await server.result('pattern.put', <String, Object?>{
        'index': 0,
        'pattern': normalize(rig.session.pattern.copyWith(name: 'Agent').toJson()),
        'commit': 'now',
      });
      await server.result('pattern.select', <String, Object?>{
        'index': 3,
        'commit': 'now',
      });
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(
        server.notificationsNamed('project.changed'),
        isEmpty,
        reason: 'agent changes must not echo back',
      );

      // User edit on the current pattern (3).
      rig.gb.sequencer.togglePad(0);
      await waitFor(() => server.notificationsNamed('project.changed').isNotEmpty);
      expect(
        (server.notificationsNamed('project.changed').single['params']!
            as Map<Object?, Object?>)['patternIndex'],
        3,
      );

      // User undo of the agent's edit is a user edit of pattern 0 as well.
      rig.session.undo(); // undoes the step toggle (pattern 3)
      rig.session.undo(); // undoes the agent put (pattern 0)
      await waitFor(() => server.notificationsNamed('project.changed').length >= 3);
      final indices = server
          .notificationsNamed('project.changed')
          .map((m) => (m['params']! as Map<Object?, Object?>)['patternIndex'])
          .toList();
      expect(indices, containsAll(<int>[0, 3]));
    });

    test('state.changed only on change and at most 10 Hz', () async {
      await waitFor(() => server.notificationsNamed('state.changed').isNotEmpty);
      final initial = server.notificationsNamed('state.changed').last['params']!
          as Map<Object?, Object?>;
      expect(initial['playing'], isFalse);
      expect(initial['step'], -1);

      // Nothing changes -> nothing is sent.
      final before = server.notificationsNamed('state.changed').length;
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(server.notificationsNamed('state.changed').length, before);

      rig.gb.transport.play();
      final start = server.clock.elapsed;
      final sw = Stopwatch()..start();
      for (var i = 0; i < 40; i++) {
        rig.stepTo(i % 16, 5);
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      rig.stepTo(7, 5);
      final busyMs = sw.elapsedMilliseconds;
      await Future<void>.delayed(const Duration(milliseconds: 300));

      final burst = <({Map<String, Object?> msg, Duration at})>[
        for (final n in server.notifications)
          if (n.msg['method'] == 'state.changed' && n.at >= start) n,
      ];
      // ≤ 10 Hz: about one per 100 ms (+ leading and trailing message).
      expect(burst.length, lessThanOrEqualTo(busyMs ~/ 100 + 3));
      expect(burst.length, greaterThanOrEqualTo(2));
      for (var i = 1; i < burst.length; i++) {
        expect(
          (burst[i].at - burst[i - 1].at).inMilliseconds,
          greaterThanOrEqualTo(60),
          reason: 'spacing between state.changed messages',
        );
      }
      final last = burst.last.msg['params']! as Map<Object?, Object?>;
      expect(last['playing'], isTrue);
      expect(last['step'], 7);
      expect(last['patternIndex'], rig.session.currentPatternIndex);
    });
  });

  group('robustness', () {
    test('reconnects after a server restart', () async {
      await connect();
      final port = server.port;
      await server.stop();
      await waitFor(
        () => link.status != AgentLinkStatus.connected,
        reason: 'disconnect noticed',
      );
      expect(rig.session.message.value, 'Agent Link disconnected');
      expect(link.serverName, isNull);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await server.start(port: port);
      await waitFor(
        () => link.status == AgentLinkStatus.connected,
        timeout: const Duration(seconds: 8),
        reason: 'reconnected',
      );
      expect(server.hellos.length, 2);
      final r = await server.result('session.getState');
      expect(r['schemaVersion'], 3);
    });

    test('backoff: retries while the server is down', () async {
      await server.stop();
      link.setUrl(server.url);
      link.setEnabled(true);
      await waitFor(() => link.status == AgentLinkStatus.error);
      expect(link.lastError, contains('retrying'));
      await server.start(port: server.port);
      await waitFor(
        () => link.status == AgentLinkStatus.connected,
        timeout: const Duration(seconds: 8),
      );
    });

    test('disable closes the connection cleanly', () async {
      await connect();
      expect(server.socket, isNotNull);
      link.setEnabled(false);
      expect(link.status, AgentLinkStatus.off);
      expect(link.serverName, isNull);
      await waitFor(() => server.socket == null, reason: 'server saw close');
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.hellos.length, 1, reason: 'no reconnect while disabled');
    });

    test('oversized message drops the connection, then reconnects', () async {
      link.dispose();
      link = makeLink(maxMessageChars: 1024);
      await connect();
      server.sendRaw(jsonEncode(<String, Object?>{
        'jsonrpc': '2.0',
        'id': 99,
        'method': 'session.getState',
        'params': <String, Object?>{'pad': 'x' * 2000},
      }));
      await waitFor(() => link.status == AgentLinkStatus.error);
      expect(link.lastError, contains('larger'));
      await waitFor(
        () => link.status == AgentLinkStatus.connected,
        reason: 'reconnect',
      );
      expect(server.hellos.length, 2);
    });

    test('dispose while connected is clean', () async {
      await connect();
      link.dispose();
      await waitFor(() => server.socket == null);
      link = makeLink(); // for tearDown
    });
  });
}
