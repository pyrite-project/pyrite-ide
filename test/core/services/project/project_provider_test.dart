import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/services/file/file_provider.dart';
import 'package:pyrite_ide/core/services/message/ide_message.dart';
import 'package:pyrite_ide/core/services/persistence/file/project_persistence.dart';
import 'package:pyrite_ide/core/services/persistence/persistence_manager.dart';
import 'package:pyrite_ide/core/services/project/project_context.dart';
import 'package:pyrite_ide/core/services/project/project_provider.dart';

void main() {
  late Directory dir;
  late File manifest;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('project_context_');
    manifest = File(p.join(dir.path, 'project.toml'));
  });
  tearDown(() => dir.delete(recursive: true));
  test('恢复、快速切换和关闭不保留旧项目', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final files = container.read(fileProvider.notifier);
    expect(await container.read(projectProvider.future), isNull);
    await manifest.writeAsString('kind="mpy"');
    files.setDirectory(dir);
    expect(
      (await container.read(projectProvider.future))!.kind,
      ProjectKind.mpy,
    );
    final other = await Directory(p.join(dir.path, 'another')).create();
    files.setDirectory(dir);
    files.setDirectory(other);
    expect((await container.read(projectProvider.future))!.root, other.path);
    expect(container.read(persistedProjectPathProvider), other.path);
    files.closeDirectory();
    final saved = ProjectPersistedData(
      projectPath: container.read(persistedProjectPathProvider),
    );
    expect(ProjectPersistedData.fromJson(saved.toJson()).projectPath, isNull);
    expect(await container.read(projectProvider.future), isNull);
  });

  test('坏清单只提示一次，修复后复发可再次提示', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(projectIssueNotificationsProvider);
    await manifest.writeAsString('kind=');
    container.read(fileProvider.notifier).setDirectory(dir);
    await container.read(projectProvider.future);
    await container.pump();
    final issue = container.read(ideMessageProvider).single;
    expect(issue.type, IdeMessageType.error);
    expect(issue.message, contains('普通文件夹'));
    expect(issue.message, contains('project.toml'));
    container.read(ideMessageProvider.notifier).dismiss(issue.id);
    await container.refresh(projectProvider.future);
    await container.pump();
    expect(container.read(ideMessageProvider), isEmpty);
    await manifest.writeAsString('kind="mpy"');
    await container.refresh(projectProvider.future);
    await manifest.writeAsString('kind=');
    await container.refresh(projectProvider.future);
    await container.pump();
    expect(container.read(ideMessageProvider).single.message, issue.message);
  });

  test('外部替换损坏清单后能恢复', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await manifest.writeAsString('kind=');
    container.read(fileProvider.notifier).setDirectory(dir);
    final ready = Completer<void>();
    container.listen(projectProvider, (_, next) {
      if (next.asData?.value?.kind == ProjectKind.exp && !ready.isCompleted) {
        ready.complete();
      }
    });
    expect((await container.read(projectProvider.future))!.error, isNotNull);
    await File('${manifest.path}.new').writeAsString('kind="exp"');
    await File('${manifest.path}.new').rename(manifest.path);
    await ready.future.timeout(const Duration(seconds: 5));
  }, skip: !FileSystemEntity.isWatchSupported);
}
