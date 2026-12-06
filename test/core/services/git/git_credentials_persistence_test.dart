import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pyrite_ide/core/services/git/git_models.dart';
import 'package:pyrite_ide/core/services/git/git_provider.dart';
import 'package:pyrite_ide/core/services/git/git_repository_service.dart';
import 'package:pyrite_ide/core/services/security/secret_store.dart';
import 'package:pyrite_ide/core/services/security/secret_store_provider.dart';

/// A repository service that reports no repository, so the notifier's startup
/// refresh never shells out to git.
class _EmptyGitService extends GitRepositoryService {
  @override
  Future<GitRepositorySnapshot?> loadSnapshot(String? workspacePath) async =>
      null;

  @override
  Future<String?> discoverRoot(String? workspacePath) async => workspacePath;
}

const _draft = GitCredentialDraft(
  mode: GitCredentialMode.httpsToken,
  username: 'octocat',
  token: 'ghp_secret_token',
);

const _saveDelay = Duration(milliseconds: 20);

ProviderContainer _container(InMemorySecretStore store) {
  final container = ProviderContainer(
    overrides: [
      secretStoreProvider.overrideWithValue(store),
      gitCredentialsSaveDelayProvider.overrideWithValue(_saveDelay),
      gitRepositoryServiceProvider.overrideWithValue(_EmptyGitService()),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

/// Lets the constructor microtask and the debounce timer run.
Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 60));

void main() {
  test('saves a draft and restores it in a later notifier', () async {
    final store = InMemorySecretStore();

    final first = _container(store);
    first.read(gitProvider.notifier).updateCredentials(_draft);
    // The debounce means nothing is written synchronously.
    expect(store.values.containsKey(GitNotifier.credentialsSecretKey), isFalse);
    await _settle();
    expect(store.values[GitNotifier.credentialsSecretKey], isNotNull);
    expect(
      store.values[GitNotifier.credentialsSecretKey],
      contains('ghp_secret_token'),
    );

    final second = _container(store);
    second.read(gitProvider.notifier);
    await _settle();

    final restored = second.read(gitProvider).credentials;
    expect(restored.mode, GitCredentialMode.httpsToken);
    expect(restored.username, 'octocat');
    expect(restored.token, 'ghp_secret_token');
  });

  test('mode none deletes the stored entry', () async {
    final store = InMemorySecretStore();
    final container = _container(store);
    container.read(gitProvider.notifier).updateCredentials(_draft);
    await _settle();
    expect(store.values[GitNotifier.credentialsSecretKey], isNotNull);

    container
        .read(gitProvider.notifier)
        .updateCredentials(const GitCredentialDraft());
    await _settle();
    expect(store.values[GitNotifier.credentialsSecretKey], isNull);
  });

  test('restoring does not overwrite a draft the user already typed', () async {
    final store = InMemorySecretStore({
      GitNotifier.credentialsSecretKey:
          '{"mode":"httpsToken","username":"stored","token":"stored-token"}',
    });
    final container = _container(store);

    // Sorted deliberately: the restore runs on a microtask, so this is the
    // same order the page sees when the user types before the store answers.
    final notifier = container.read(gitProvider.notifier);
    notifier.updateCredentials(
      _draft.copyWith(username: 'typed', token: 'typed-token'),
    );
    await _settle();

    expect(container.read(gitProvider).credentials.username, 'typed');
    expect(container.read(gitProvider).credentials.token, 'typed-token');
  });

  test('forgetting clears the store and the secret inputs', () async {
    final store = InMemorySecretStore();
    final container = _container(store);
    final notifier = container.read(gitProvider.notifier);
    notifier.updateCredentials(_draft);
    await _settle();

    await notifier.forgetSavedCredentials();

    expect(store.values[GitNotifier.credentialsSecretKey], isNull);
    expect(container.read(gitProvider).credentials.token, isEmpty);
    // The username is not a secret to erase; the draft keeps what the user
    // typed and only the secret fields are blanked.
    expect(container.read(gitProvider).credentials.username, 'octocat');

    // Nothing writes the blanked draft back after a forget.
    await _settle();
    expect(store.values[GitNotifier.credentialsSecretKey], isNull);
  });

  test('an undecodable stored value is ignored and logged', () async {
    final store = InMemorySecretStore({
      GitNotifier.credentialsSecretKey: 'not json at all',
    });
    final container = _container(store);
    container.read(gitProvider.notifier);
    await _settle();

    expect(container.read(gitProvider).credentials, isA<GitCredentialDraft>());
    expect(
      container.read(gitProvider).credentials.mode,
      GitCredentialMode.none,
    );
  });

  test('serializes every field of the draft', () {
    const draft = GitCredentialDraft(
      mode: GitCredentialMode.sshKey,
      username: 'u',
      publicKeyPath: '/p/id_rsa.pub',
      privateKeyPath: '/p/id_rsa',
      passphrase: 'pp',
    );
    final restored = GitCredentialDraft.fromJson(draft.toJson());
    expect(restored.mode, GitCredentialMode.sshKey);
    expect(restored.publicKeyPath, '/p/id_rsa.pub');
    expect(restored.privateKeyPath, '/p/id_rsa');
    expect(restored.passphrase, 'pp');
  });

  test('an unknown mode falls back to none', () {
    expect(
      GitCredentialDraft.fromJson(const {'mode': 'future-mode'}).mode,
      GitCredentialMode.none,
    );
  });
}
