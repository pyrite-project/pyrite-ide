import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/i18n/i18n_provider.dart';
import 'package:pyrite_ide/core/services/data_registry.dart';
import 'package:pyrite_ide/core/services/file/local_backend.dart';
import 'package:pyrite_ide/core/services/file/local_tree.dart';
import 'package:pyrite_ide/core/services/git/git_models.dart';
import 'package:pyrite_ide/core/services/git/git_repository_service.dart';
import 'package:pyrite_ide/core/services/git/git_status_summary_provider.dart';
import 'package:pyrite_ide/core/services/logging/app_log.dart';
import 'package:pyrite_ide/core/services/security/secret_store.dart';
import 'package:pyrite_ide/core/services/security/secret_store_provider.dart';
import 'package:pyrite_ide/core/utils/display_path.dart';

final gitRepositoryServiceProvider = Provider<GitRepositoryService>((ref) {
  // 服务实例（含 _tr 闭包）会作为 isolate 消息发送，translate 只能捕获纯数据
  // 快照：translateFor(ref) 会让消息经由 ref 带上整个 ProviderContainer，
  // 报 "object is unsendable"。locale / 注册表变化时重建服务以刷新快照。
  final locale = ref.watch(activeLocaleProvider);
  final registry = ref.watch(dataRegistryProvider);
  return GitRepositoryService(
    translate: translateFromLocaleSnapshot(
      locale: locale,
      packs: {
        for (final name in {locale, defaultLocale})
          name:
              registry
                  .getLocale(name)
                  ?.map((key, value) => MapEntry(key, '$value')) ??
              const {},
      },
    ),
  );
});

final gitProvider = StateNotifierProvider<GitNotifier, GitViewState>((ref) {
  return GitNotifier(ref);
});

/// How long a credential edit waits before it is written to the secret store.
///
/// The credential form calls [GitNotifier.updateCredentials] on every
/// keystroke; writing each prefix would mean a DPAPI call and a file write per
/// character and would leave every partial token on disk on the way to the
/// final one. Tests override this with [Duration.zero].
final gitCredentialsSaveDelayProvider = Provider<Duration>(
  (ref) => const Duration(milliseconds: 800),
);

class GitNotifier extends StateNotifier<GitViewState> {
  GitNotifier(this.ref) : super(const GitViewState()) {
    AppLog.d('git', 'GitNotifier created');
    ref.listen(localWorkspaceProvider, (_, next) {
      AppLog.d('git', 'localWorkspaceProvider changed path=${next?.path}');
      refresh(workspacePath: next?.path);
    });
    Future.microtask(() async {
      await _restoreCredentials();
      await refresh(workspacePath: ref.read(localWorkspaceProvider)?.path);
    });
  }

  final Ref ref;
  StreamSubscription<FileSystemEvent>? _workspaceWatch;
  Timer? _refreshDebounce;
  Timer? _credentialsSaveTimer;
  String? _watchedRootPath;

  /// Secret-store key holding the serialized [GitCredentialDraft].
  ///
  /// The store encrypts the blob at rest; the value handed to it is JSON so the
  /// draft round-trips field by field.
  static const credentialsSecretKey = 'git.credentials';

  /// Fingerprint of the last value written to the store.
  ///
  /// Prevents the debounce timer from rewriting an unchanged draft and stops
  /// the restore itself from scheduling an immediate save.
  String? _persistedCredentialsFingerprint;

  SecretStore get _secretStore => ref.read(secretStoreProvider);

  /// busy 期间收到的刷新请求。
  ///
  /// 旧实现会在 busy 时递归重排 timer，结果既没有真正刷新、又让 timer 永远
  /// 在转；这里改成“记一个挂起标记，空闲后补一次”，保证事件不丢也不循环。
  bool _pendingWatchedRefresh = false;

  GitRepositoryService get _service => ref.read(gitRepositoryServiceProvider);

  /// Renders [key] in the active locale.
  ///
  /// `lastMessage` and `error` stay plain strings: the page reads them once and
  /// shows them, so translating at the point of assignment is enough and keeps
  /// the state model unchanged.
  String _msg(I18nKey key) => translate(ref, key);

  /// Same, with `{placeholder}` values.
  String _msgWith(I18nKey key, Map<String, String> values) =>
      translateWithReplacements(ref, key, values);

  Future<void> refresh({String? workspacePath}) async {
    if (state.isBusy) {
      // 不再直接丢弃：记下挂起刷新，当前操作结束（isBusy=false）后补一次。
      _pendingWatchedRefresh = true;
      AppLog.d('git', 'GitNotifier.refresh deferred because state.isBusy=true');
      return;
    }
    final path = workspacePath ?? ref.read(localWorkspaceProvider)?.path;
    if (AppLog.debugEnabled) {
      AppLog.d(
        'git',
        'GitNotifier.refresh requested workspacePath=$path '
            'currentSnapshot=${_snapshotSummary(state.snapshot)}',
      );
    }
    await _run(
      () async {
        await _loadAndApplySnapshot(path);
      },
      success: null,
      refreshAfter: false,
    );
  }

  Future<void> initRepository() async {
    final path = state.workspacePath ?? ref.read(localWorkspaceProvider)?.path;
    if (path == null || path.isEmpty) {
      state = state.copyWith(error: _msg(I18nKey.gitMessageOpenFolderFirst));
      return;
    }

    await _run(
      () async {
        await _service.initRepository(path);
        await _loadAndApplySnapshot(path);
        state = state.copyWith(
          lastMessage: _msg(I18nKey.gitMessageRepositoryInitialized),
          clearError: true,
        );
      },
      success: null,
      refreshAfter: false,
    );
  }

  void updateCredentials(GitCredentialDraft credentials) {
    state = state.copyWith(credentials: credentials, clearError: true);
    _scheduleCredentialsSave();
  }

  /// Removes the stored credentials and blanks the secret fields in the form.
  ///
  /// The clear is not persisted back as a blank record: the user asked for the
  /// store to be empty, and the next launch should start from "no credentials"
  /// rather than from a mode that promises a token that no longer exists.
  Future<void> forgetSavedCredentials() async {
    _credentialsSaveTimer?.cancel();
    state = state.copyWith(
      credentials: state.credentials.copyWith(token: '', passphrase: ''),
      clearError: true,
    );
    _persistedCredentialsFingerprint = _credentialsFingerprint(
      state.credentials,
    );
    await _secretStore.delete(credentialsSecretKey);
    AppLog.i('git', 'forgot the stored git credentials');
  }

  void _scheduleCredentialsSave() {
    _credentialsSaveTimer?.cancel();
    _credentialsSaveTimer = Timer(
      ref.read(gitCredentialsSaveDelayProvider),
      () => unawaited(_persistCredentials()),
    );
  }

  Future<void> _persistCredentials() async {
    final draft = state.credentials;
    final fingerprint = _credentialsFingerprint(draft);
    if (_persistedCredentialsFingerprint == fingerprint) return;
    _persistedCredentialsFingerprint = fingerprint;
    if (draft.mode == GitCredentialMode.none) {
      await _secretStore.delete(credentialsSecretKey);
      return;
    }
    await _secretStore.write(credentialsSecretKey, fingerprint);
  }

  /// Loads the saved draft once, without clobbering anything typed meanwhile.
  Future<void> _restoreCredentials() async {
    final raw = await _secretStore.read(credentialsSecretKey);
    if (raw == null) return;
    if (!state.credentials.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final draft = GitCredentialDraft.fromJson(
        Map<String, dynamic>.from(decoded),
      );
      _persistedCredentialsFingerprint = _credentialsFingerprint(draft);
      state = state.copyWith(credentials: draft);
      // The mode only: the token and passphrase never reach a log.
      AppLog.i(
        'git',
        'restored stored git credentials mode=${draft.mode.name}',
      );
    } catch (error) {
      AppLog.w(
        'git',
        'stored git credentials could not be decoded',
        error: error,
      );
    }
  }

  String _credentialsFingerprint(GitCredentialDraft draft) =>
      jsonEncode(draft.toJson());

  Future<void> selectPath(String path, {bool? staged}) async {
    final rootPath = await _rootPath();
    if (rootPath == null) return;
    await _run(
      () async {
        await _selectPathPatch(rootPath, path, staged: staged);
      },
      success: null,
      refreshAfter: false,
    );
  }

  Future<void> blameSelected() async {
    final selectedPath = state.selectedPath;
    if (selectedPath == null) return;
    await showBlame(selectedPath);
  }

  Future<void> stage(String path) async {
    await _runRoot(
      (root) async => _service.stage(root, [path]),
      success: _msgWith(I18nKey.gitMessageStaged, {
        'path': displayPathName(path),
      }),
      selectPathAfterRefresh: path,
      selectStagedAfterRefresh: true,
    );
  }

  Future<void> unstage(String path) async {
    await _runRoot(
      (root) async => _service.unstage(root, [path]),
      success: _msgWith(I18nKey.gitMessageUnstaged, {
        'path': displayPathName(path),
      }),
      selectPathAfterRefresh: path,
      selectStagedAfterRefresh: false,
    );
  }

  Future<void> discardChanges(GitStatusEntry entry) async {
    await _runRoot(
      (root) async => _service.discardChanges(root, entry),
      success: _msgWith(I18nKey.gitMessageDiscarded, {
        'path': displayPathName(entry.path),
      }),
    );
  }

  Future<void> stageAll() async {
    final paths = state.snapshot?.statusEntries
        .where((entry) => entry.isUnstaged || entry.isConflicted)
        .map((entry) => entry.path)
        .toList();
    if (paths == null || paths.isEmpty) return;
    await _runRoot(
      (root) async => _service.stage(root, paths),
      success: _msg(I18nKey.gitMessageStagedAll),
    );
  }

  Future<void> unstageAll() async {
    final paths = state.snapshot?.statusEntries
        .where((entry) => entry.isStaged)
        .map((entry) => entry.path)
        .toList();
    if (paths == null || paths.isEmpty) return;
    await _runRoot(
      (root) async => _service.unstage(root, paths),
      success: _msg(I18nKey.gitMessageUnstagedAll),
    );
  }

  Future<void> commit(GitCommitInput input) async {
    await _runRoot(
      (root) async => _service.commit(root, input),
      success: _msg(I18nKey.gitMessageCommitted),
    );
  }

  Future<void> createBranch(String name) async {
    await _runRoot(
      (root) async => _service.createBranch(root, name),
      success: _msgWith(I18nKey.gitMessageBranchCreated, {'name': name}),
    );
  }

  Future<GitCheckoutBlocked?> checkoutBranch(
    String name, {
    bool remote = false,
  }) async {
    return _checkoutBranch(
      name,
      remote: remote,
      action: (root) => _service.checkoutBranch(root, name, remote: remote),
      success: _msgWith(I18nKey.gitMessageBranchCheckedOut, {'name': name}),
    );
  }

  Future<void> checkoutBranchWithStash(
    String name, {
    bool remote = false,
  }) async {
    await _runRoot(
      (root) => _service.checkoutBranchWithStash(root, name, remote: remote),
      success: _msgWith(I18nKey.gitMessageBranchStashedAndCheckedOut, {
        'name': name,
      }),
    );
  }

  Future<void> checkoutBranchWithMerge(
    String name, {
    bool remote = false,
  }) async {
    await _runRoot(
      (root) => _service.checkoutBranchWithMerge(root, name, remote: remote),
      success: _msgWith(I18nKey.gitMessageBranchMigratedAndCheckedOut, {
        'name': name,
      }),
    );
  }

  Future<void> forceCheckoutBranch(String name, {bool remote = false}) async {
    await _runRoot(
      (root) => _service.forceCheckoutBranch(root, name, remote: remote),
      success: _msgWith(I18nKey.gitMessageBranchForceCheckedOut, {
        'name': name,
      }),
    );
  }

  Future<void> discardPathsAndCheckoutBranch(
    String name,
    Iterable<String> paths, {
    bool remote = false,
  }) async {
    await _runRoot(
      (root) => _service.discardTrackedPathsAndCheckoutBranch(
        root,
        name,
        paths,
        remote: remote,
      ),
      success: _msgWith(I18nKey.gitMessageBranchDiscardedAndCheckedOut, {
        'name': name,
      }),
    );
  }

  Future<void> stash(GitCommitInput input) async {
    await _runRoot(
      (root) async => _service.stash(root, input),
      success: _msg(I18nKey.gitMessageStashCreated),
    );
  }

  Future<void> applyStash(int index, {bool pop = false}) async {
    await _runRoot(
      (root) async => _service.applyStash(root, index, pop: pop),
      success: pop
          ? _msgWith(I18nKey.gitMessageStashPopped, {'index': '$index'})
          : _msgWith(I18nKey.gitMessageStashApplied, {'index': '$index'}),
    );
  }

  Future<void> dropStash(int index) async {
    await _runRoot(
      (root) async => _service.dropStash(root, index),
      success: _msgWith(I18nKey.gitMessageStashDropped, {'index': '$index'}),
    );
  }

  Future<void> fetch(String remote) async {
    await _runRoot(
      (root) async => _service.fetch(root, remote, state.credentials),
      success: null,
    );
  }

  Future<void> push(String remote) async {
    await _runRoot(
      (root) async => _service.push(root, remote, state.credentials),
      success: null,
    );
  }

  Future<void> pull(String remote) async {
    await _runRoot(
      (root) async => _service.pull(root, remote, state.credentials),
      success: null,
    );
  }

  Future<void> addRemote(String name, String url) async {
    await _runRoot(
      (root) async => _service.addRemote(root, name, url),
      success: _msgWith(I18nKey.gitMessageRemoteAdded, {'name': name}),
    );
  }

  Future<void> merge(String targetSpec) async {
    await _runRoot(
      (root) async => _service.merge(root, targetSpec),
      success: _msgWith(I18nKey.gitMessageMergeStarted, {'target': targetSpec}),
    );
  }

  Future<void> rebase(String targetSpec, GitCommitInput input) async {
    await _runRoot(
      (root) async => _service.rebase(root, targetSpec, input),
      success: _msgWith(I18nKey.gitMessageRebaseStarted, {
        'target': targetSpec,
      }),
    );
  }

  Future<void> continueRebase(GitCommitInput input) async {
    await _runRoot(
      (root) async => _service.continueRebase(root, input),
      success: _msg(I18nKey.gitMessageRebaseContinued),
    );
  }

  Future<void> abortRebase() async {
    await _runRoot(
      (root) async => _service.abortRebase(root),
      success: _msg(I18nKey.gitMessageRebaseAborted),
    );
  }

  Future<void> cherryPick(String targetSpec) async {
    await _runRoot(
      (root) async => _service.cherryPick(root, targetSpec),
      success: _msgWith(I18nKey.gitMessageCherryPicked, {'target': targetSpec}),
    );
  }

  Future<void> markResolved(String path) async {
    await _runRoot(
      (root) async => _service.markResolved(root, path),
      success: _msgWith(I18nKey.gitMessageMarkedResolved, {
        'path': displayPathName(path),
      }),
    );
  }

  Future<void> acceptConflictSide(String path, GitConflictSide side) async {
    await _runRoot(
      (root) async => _service.acceptConflictSide(root, path, side),
      success: _msg(I18nKey.gitMessageConflictResolvedApplied),
    );
  }

  Future<void> createTag(String name, {String message = ''}) async {
    await _runRoot(
      (root) async => _service.createTag(root, name, message: message),
      success: message.trim().isEmpty
          ? _msgWith(I18nKey.gitMessageTagCreated, {'name': name})
          : _msgWith(I18nKey.gitMessageTagCreatedAnnotated, {'name': name}),
    );
  }

  Future<void> deleteTag(String name, {String? remoteName}) async {
    await _runRoot(
      (root) async => _service.deleteTag(
        root,
        name,
        remoteName: remoteName,
        draft: state.credentials,
      ),
      success: remoteName == null || remoteName.isEmpty
          ? _msgWith(I18nKey.gitMessageTagDeleted, {'name': name})
          : _msgWith(I18nKey.gitMessageTagDeletedLocalAndRemote, {
              'remote': remoteName,
              'name': name,
            }),
    );
  }

  /// 查询分支在本地/远端的删除目标。
  ///
  /// 页面需要提前知道“是否存在同名远端分支”，才能在删除本地后单独询问是否
  /// 一并删除远端；失败时把错误写回 state 并返回 null。
  Future<GitBranchDeletionTarget?> inspectBranchDeletionTarget(
    String name,
  ) async {
    final rootPath = await _rootPath();
    if (rootPath == null) {
      state = state.copyWith(error: _msg(I18nKey.gitErrorNotARepository));
      return null;
    }
    try {
      return await _service.inspectBranchDeletionTarget(rootPath, name);
    } catch (error) {
      AppLog.d(
        'git',
        'GitNotifier.inspectBranchDeletionTarget error name=$name',
        error: error,
      );
      state = state.copyWith(error: error.toString());
      return null;
    }
  }

  Future<void> deleteBranch(
    GitBranchInfo branch, {
    bool includeRemote = false,
    bool force = false,
  }) async {
    if (branch.isRemote) {
      final separator = branch.name.indexOf('/');
      if (separator <= 0) {
        state = state.copyWith(
          error: _msgWith(I18nKey.gitErrorCannotResolveRemoteBranch, {
            'name': branch.name,
          }),
        );
        return;
      }
      await _runRoot(
        (root) async => _service.deleteRemoteBranch(
          root,
          branch.name.substring(0, separator),
          branch.name.substring(separator + 1),
          state.credentials,
        ),
        success: _msgWith(I18nKey.gitMessageRemoteBranchDeleted, {
          'branch': branch.name,
        }),
      );
      return;
    }

    final currentRoot = await _rootPath();
    if (currentRoot == null) {
      state = state.copyWith(error: _msg(I18nKey.gitErrorNotARepository));
      return;
    }
    final target = await _service.inspectBranchDeletionTarget(
      currentRoot,
      branch.name,
    );
    await _runRoot(
      (root) async {
        await _service.deleteBranch(root, branch.name, force: force);
        if (includeRemote && target.hasRemote) {
          return _service.deleteRemoteBranch(
            root,
            target.remoteName,
            branch.name,
            state.credentials,
          );
        }
        return null;
      },
      success: includeRemote && target.hasRemote
          ? _msgWith(I18nKey.gitMessageBranchDeletedWithRemote, {
              'name': target.remoteBranchName,
            })
          : _msgWith(I18nKey.gitMessageBranchDeleted, {'name': branch.name}),
    );
  }

  Future<void> renameBranch(
    GitBranchInfo branch,
    String newName, {
    bool force = false,
  }) async {
    await _runRoot(
      (root) async =>
          _service.renameBranch(root, branch.name, newName, force: force),
      success: _msgWith(I18nKey.gitMessageBranchRenamed, {'name': newName}),
    );
  }

  Future<void> setRemoteUrl(String name, String url) async {
    await _runRoot(
      (root) async => _service.setRemoteUrl(root, name, url),
      success: _msgWith(I18nKey.gitMessageRemoteUrlUpdated, {'name': name}),
    );
  }

  Future<void> renameRemote(String oldName, String newName) async {
    await _runRoot(
      (root) async => _service.renameRemote(root, oldName, newName),
      success: _msgWith(I18nKey.gitMessageRemoteRenamed, {
        'from': oldName,
        'to': newName,
      }),
    );
  }

  Future<void> deleteRemote(String name) async {
    await _runRoot(
      (root) async => _service.deleteRemote(root, name),
      success: _msgWith(I18nKey.gitMessageRemoteDeleted, {'name': name}),
    );
  }

  /// 打开某个文件的 blame，并记录当前 blame 文件路径。
  Future<void> showBlame(String path) async {
    final rootPath = await _rootPath();
    if (rootPath == null) return;
    await _run(
      () async {
        final blame = await _service.blame(rootPath, path);
        state = state.copyWith(
          blame: blame,
          blamePath: path,
          lastMessage: blame.isEmpty
              ? _msgWith(I18nKey.gitMessageBlameEmpty, {
                  'path': displayPathName(path),
                })
              : _msgWith(I18nKey.gitMessageBlameLoaded, {
                  'path': displayPathName(path),
                  'count': '${blame.length}',
                }),
        );
      },
      success: null,
      refreshAfter: false,
    );
  }

  void clearBlame() {
    state = state.copyWith(blame: const [], clearBlamePath: true);
  }

  Future<void> createWorktree(String name, String path) async {
    await _runRoot(
      (root) async => _service.createWorktree(root, name, path),
      success: _msgWith(I18nKey.gitMessageWorktreeCreated, {'name': name}),
    );
  }

  Future<void> pruneWorktree(String name) async {
    await _runRoot(
      (root) async => _service.pruneWorktree(root, name),
      success: _msgWith(I18nKey.gitMessageWorktreePruned, {'name': name}),
    );
  }

  Future<void> updateSubmodule(String name) async {
    await _runRoot(
      (root) async => _service.updateSubmodule(root, name, state.credentials),
      success: _msgWith(I18nKey.gitMessageSubmoduleUpdated, {'name': name}),
    );
  }

  Future<void> writeCommitGraph() async {
    await _runRoot(
      (root) async => _service.writeCommitGraph(root),
      success: _msg(I18nKey.gitMessageCommitGraphWritten),
    );
  }

  Future<String?> _rootPath() async {
    return state.snapshot?.rootPath ??
        await _service.discoverRoot(state.workspacePath);
  }

  Future<void> _runRoot(
    FutureOr<Object?> Function(String rootPath) action, {
    String? success,
    String? selectPathAfterRefresh,
    bool? selectStagedAfterRefresh,
  }) async {
    final rootPath = await _rootPath();
    if (rootPath == null) {
      state = state.copyWith(error: _msg(I18nKey.gitErrorNotARepository));
      return;
    }
    await _run(
      () async {
        final result = await action(rootPath);
        state = state.copyWith(
          lastMessage: result?.toString() ?? success,
          clearError: true,
        );
      },
      success: null,
      afterRefresh: selectPathAfterRefresh == null
          ? null
          : () => _selectPathPatch(
              rootPath,
              selectPathAfterRefresh,
              staged: selectStagedAfterRefresh,
              lastMessage: success,
            ),
    );
  }

  Future<GitCheckoutBlocked?> _checkoutBranch(
    String name, {
    required bool remote,
    required Future<void> Function(String rootPath) action,
    required String success,
  }) async {
    final rootPath = await _rootPath();
    if (rootPath == null) {
      state = state.copyWith(error: _msg(I18nKey.gitErrorNotARepository));
      return null;
    }

    state = state.copyWith(
      isBusy: true,
      clearError: true,
      clearLastMessage: true,
    );
    try {
      await action(rootPath);
      state = state.copyWith(lastMessage: success, clearError: true);
      await _loadAndApplySnapshot(
        state.workspacePath ?? ref.read(localWorkspaceProvider)?.path,
      );
      // Switching branches swaps the files the pane lists, so it is re-read
      // before the caller gets control back.
      ref.read(localFileItemsProvider.notifier).requestReload();
      return null;
    } on GitCheckoutBlockedException catch (error) {
      state = state.copyWith(clearError: true);
      return GitCheckoutBlocked(
        branchName: name,
        remote: remote,
        paths: error.paths,
        message: error.message,
      );
    } catch (error) {
      AppLog.d(
        'git',
        'GitNotifier.checkoutBranch error name=$name remote=$remote',
        error: error,
      );
      state = state.copyWith(error: error.toString());
      return null;
    } finally {
      state = state.copyWith(isBusy: false);
      _flushPendingRefresh();
    }
  }

  Future<void> _run(
    FutureOr<void> Function() action, {
    String? success,
    bool refreshAfter = true,
    FutureOr<void> Function()? afterRefresh,
  }) async {
    state = state.copyWith(
      isBusy: true,
      clearError: true,
      clearLastMessage: success == null,
    );
    try {
      await action();
      if (success != null) {
        state = state.copyWith(lastMessage: success, clearError: true);
      }
      if (refreshAfter) {
        await _loadAndApplySnapshot(
          state.workspacePath ?? ref.read(localWorkspaceProvider)?.path,
        );
      }
      await afterRefresh?.call();
      // A git operation rewrites the working tree — a checkout brings files in
      // and out, a pull moves them, a discarded `.gitignore` restyles the whole
      // pane — so the file pane is re-read here, once, for every operation.
      ref.read(localFileItemsProvider.notifier).requestReload();
    } catch (error) {
      AppLog.d('git', 'GitNotifier._run error', error: error);
      state = state.copyWith(error: error.toString());
    } finally {
      state = state.copyWith(isBusy: false);
      _flushPendingRefresh();
    }
  }

  Future<void> _selectPathPatch(
    String rootPath,
    String path, {
    bool? staged,
    String? lastMessage,
  }) async {
    final entry = _findStatusEntry(state.snapshot, path);
    final selectedStaged = entry == null
        ? staged ?? false
        : _selectedStagedForEntry(entry, staged);
    final patch = entry == null
        ? await _service.diffForPath(rootPath, path, staged: selectedStaged)
        : await _service.diffForEntry(rootPath, entry, staged: selectedStaged);
    final history = await _service.fileHistory(rootPath, path);
    state = state.copyWith(
      selectedPath: path,
      selectedStaged: selectedStaged,
      selectedPatch: patch,
      blame: const [],
      clearBlamePath: true,
      lastMessage:
          lastMessage ??
          (history.isEmpty
              ? _msgWith(I18nKey.gitMessagePathSelected, {
                  'path': displayPathName(path),
                })
              : _msgWith(I18nKey.gitMessagePathHistoryFound, {
                  'path': displayPathName(path),
                  'count': '${history.length}',
                })),
      clearError: true,
    );
  }

  Future<void> _loadAndApplySnapshot(String? workspacePath) async {
    final stopwatch = Stopwatch()..start();
    AppLog.d(
      'git',
      'GitNotifier._loadAndApplySnapshot start workspacePath=$workspacePath '
          'selectedPath=${state.selectedPath}',
    );
    final snapshot = await _service.loadSnapshot(workspacePath);
    if (AppLog.debugEnabled) {
      AppLog.d(
        'git',
        'GitNotifier._loadAndApplySnapshot service returned '
            '${stopwatch.elapsedMilliseconds}ms ${_snapshotSummary(snapshot)}',
      );
    }
    ref.invalidate(gitStatusSummaryProvider);
    _updateWorkspaceWatch(snapshot);

    if (snapshot == null) {
      state = state.copyWith(
        snapshot: null,
        workspacePath: workspacePath,
        clearError: true,
        clearSnapshot: true,
        clearSelection: true,
      );
      return;
    }

    final selectedPath = state.selectedPath;
    var selectedPatch = state.selectedPatch;
    var selectedStaged = state.selectedStaged;
    var clearSelection = false;
    if (selectedPath != null) {
      final selectedEntry = _findStatusEntry(snapshot, selectedPath);
      if (selectedEntry == null) {
        clearSelection = true;
      } else {
        selectedStaged = _preferredSelectedStaged(selectedEntry);
        AppLog.d(
          'git',
          'GitNotifier refreshing selected diff path=$selectedPath '
              'staged=$selectedStaged',
        );
        selectedPatch = await _service.diffForEntry(
          snapshot.rootPath,
          selectedEntry,
          staged: selectedStaged,
        );
      }
    }

    state = state.copyWith(
      snapshot: snapshot,
      workspacePath: workspacePath,
      selectedPatch: selectedPatch,
      selectedStaged: selectedStaged,
      clearError: true,
      clearSelection: clearSelection,
    );
    AppLog.d(
      'git',
      'GitNotifier._loadAndApplySnapshot applied '
          '${stopwatch.elapsedMilliseconds}ms clearSelection=$clearSelection',
    );
  }

  bool _selectedStagedForEntry(GitStatusEntry entry, bool? requestedStaged) {
    if (requestedStaged == true && entry.isStaged) return true;
    if (requestedStaged == false && (entry.isUnstaged || entry.isUntracked)) {
      return false;
    }
    return _preferredSelectedStaged(entry);
  }

  bool _preferredSelectedStaged(GitStatusEntry entry) {
    if (entry.isUntracked) return false;
    if (entry.isUnstaged) return false;
    return !entry.isUnstaged && entry.isStaged;
  }

  GitStatusEntry? _findStatusEntry(
    GitRepositorySnapshot? snapshot,
    String path,
  ) {
    if (snapshot == null) return null;
    for (final entry in snapshot.statusEntries) {
      if (entry.path == path) return entry;
    }
    return null;
  }

  void _updateWorkspaceWatch(GitRepositorySnapshot? snapshot) {
    final rootPath = snapshot?.rootPath;
    if (rootPath == _watchedRootPath) return;
    _workspaceWatch?.cancel();
    _workspaceWatch = null;
    _watchedRootPath = null;
    if (rootPath == null || rootPath.isEmpty) return;

    try {
      AppLog.d('git', 'GitNotifier installing workspace watch root=$rootPath');
      _workspaceWatch = Directory(rootPath).watch(recursive: false).listen((
        event,
      ) {
        if (_isIgnoredFileEvent(event.path)) return;
        AppLog.d(
          'git',
          'GitNotifier workspace event type=${event.type} path=${event.path}',
        );
        _scheduleWatchedRefresh();
      });
      _watchedRootPath = rootPath;
      AppLog.d('git', 'GitNotifier workspace watch installed root=$rootPath');
    } on FileSystemException catch (error) {
      AppLog.d(
        'git',
        'GitNotifier workspace watch FileSystemException root=$rootPath',
        error: error,
      );
      // Some platforms or network folders do not support recursive watching.
    } on UnsupportedError catch (error) {
      AppLog.d(
        'git',
        'GitNotifier workspace watch UnsupportedError root=$rootPath',
        error: error,
      );
      // The Git page still supports manual refresh in this case.
    }
  }

  bool _isIgnoredFileEvent(String eventPath) {
    final rootPath = _watchedRootPath;
    if (rootPath == null) return true;
    final snapshot = state.snapshot;
    final ignoredRoots = [
      if (snapshot?.gitDir.isNotEmpty == true) snapshot!.gitDir,
      p.join(rootPath, '.git'),
    ];
    for (final ignoredRoot in ignoredRoots) {
      if (_isWithinOrSame(ignoredRoot, eventPath)) return true;
    }
    return false;
  }

  bool _isWithinOrSame(String parent, String child) {
    final normalizedParent = p.normalize(p.absolute(parent));
    final normalizedChild = p.normalize(p.absolute(child));
    return normalizedParent.toLowerCase() == normalizedChild.toLowerCase() ||
        p.isWithin(normalizedParent, normalizedChild);
  }

  void _scheduleWatchedRefresh() {
    _refreshDebounce?.cancel();
    _refreshDebounce = Timer(const Duration(milliseconds: 250), () {
      if (state.isBusy) {
        // 关键修复：busy 时只记录挂起，不再递归重排 timer。
        _pendingWatchedRefresh = true;
        AppLog.d('git', 'GitNotifier watched refresh deferred while busy');
        return;
      }
      _pendingWatchedRefresh = false;
      unawaited(_refreshFromWatcher());
    });
  }

  /// watcher 触发的刷新：异常统一记账，不允许静默丢失。
  Future<void> _refreshFromWatcher() async {
    try {
      await refresh(workspacePath: state.snapshot?.rootPath);
    } catch (error) {
      AppLog.d('git', 'GitNotifier._refreshFromWatcher failed', error: error);
      state = state.copyWith(error: error.toString());
    }
  }

  /// 空闲后补一次被挂起的刷新。
  ///
  /// 在所有会把 isBusy 置回 false 的路径末尾调用；这是“补刷新”的唯一出口，
  /// 避免每个操作各写一份触发逻辑。
  void _flushPendingRefresh() {
    if (!_pendingWatchedRefresh) return;
    if (state.isBusy) return;
    _pendingWatchedRefresh = false;
    AppLog.d('git', 'GitNotifier flushing deferred refresh');
    unawaited(_refreshFromWatcher());
  }

  @override
  void dispose() {
    _refreshDebounce?.cancel();
    _credentialsSaveTimer?.cancel();
    _workspaceWatch?.cancel();
    super.dispose();
  }
}

String _snapshotSummary(GitRepositorySnapshot? snapshot) {
  if (snapshot == null) return 'snapshot=null';
  return 'root=${snapshot.rootPath} branch=${snapshot.branchLabel} '
      'status=${snapshot.statusEntries.length} '
      'branches=${snapshot.branches.length} remotes=${snapshot.remotes.length} '
      'commits=${snapshot.commits.length} stagedPatch=${snapshot.stagedPatch.length} '
      'unstagedPatch=${snapshot.unstagedPatch.length}';
}
