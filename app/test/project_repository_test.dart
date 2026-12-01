import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pulsebox/data/models/models.dart';
import 'package:pulsebox/data/repository/project_repository.dart';

void main() {
  late Directory tmp;
  late ProjectRepository repo;

  File projectFile() => File(
    '${tmp.path}${Platform.pathSeparator}${ProjectRepository.folderName}'
    '${Platform.pathSeparator}${ProjectRepository.fileName}',
  );

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('pulsebox_repo_test');
    repo = ProjectRepository(
      baseDirectory: () async => tmp,
      debounce: const Duration(hours: 1),
    );
  });

  tearDown(() async {
    repo.dispose();
    await tmp.delete(recursive: true);
  });

  test('no file -> factory project', () async {
    final r = await repo.load();
    expect(r.isFactory, isTrue);
    expect(r.project.patterns.first.name, 'DEEP HOUSE');
    expect(r.problem, isNull);
  });

  test('save then load round-trips', () async {
    final original = Project().withPattern(3, GroovePattern(name: 'SAVED', bpm: 99));
    await repo.save(original);
    expect(projectFile().existsSync(), isTrue);
    final r = await repo.load();
    expect(r.project.patterns[3].name, 'SAVED');
    expect(jsonEncode(r.project.toJson()), jsonEncode(original.toJson()));
  });

  test('corrupt file -> factory project, file quarantined', () async {
    final file = projectFile();
    await file.parent.create(recursive: true);
    await file.writeAsString('{ this is not json');
    final r = await repo.load();
    expect(r.problem, isNotNull);
    expect(r.project.patterns, hasLength(256));
    expect(file.existsSync(), isFalse);
    final quarantined = file.parent
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('.corrupt-'));
    expect(quarantined, hasLength(1));
  });

  test('v1 file is migrated', () async {
    final file = projectFile();
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode({
      'schemaVersion': 1,
      'currentPatternIndex': 0,
      'patterns': [
        {'name': 'V1', 'bpm': 100, 'parts': [], 'steps': []},
      ],
    }));
    final r = await repo.load();
    expect(r.migratedFrom, 1);
    expect(r.project.patterns[0].name, 'V1');
  });

  test('debounced save + flush', () async {
    repo.scheduleSave(Project().withPattern(0, GroovePattern(name: 'DEB')));
    expect(repo.hasPendingSave, isTrue);
    await repo.flush();
    final r = await repo.load();
    expect(r.project.patterns[0].name, 'DEB');
  });
}
