import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as path;
import 'package:pyrite_ide/core/i18n/i18n_key.dart';
import 'package:pyrite_ide/core/i18n/i18n_provider.dart';
import 'package:pyrite_ide/core/models/editor.dart';
import 'package:pyrite_ide/core/services/app.dart';
import 'package:pyrite_ide/core/services/device/file_hash.dart';
import 'package:pyrite_ide/core/services/device/sync_ignore.dart';
import 'package:pyrite_ide/core/services/device/transfer_control.dart';
import 'package:pyrite_ide/core/services/editor/editor_controller_provider.dart';
import 'package:pyrite_ide/core/services/editor/editor_split.dart';
import 'package:pyrite_ide/core/services/editor/file_open_codec.dart';
import 'package:pyrite_ide/core/services/editor/tabbed_view_controller_provider.dart';
import 'package:pyrite_ide/core/services/file/board_provider.dart';
import 'package:pyrite_ide/core/services/file/board_tree.dart';
import 'package:pyrite_ide/core/services/file/canonical_path.dart';
import 'package:pyrite_ide/core/services/file/file_ops.dart';
import 'package:pyrite_ide/core/services/file/local_backend.dart' as local;
import 'package:pyrite_ide/core/services/file/local_backend.dart' as utils;
import 'package:pyrite_ide/core/services/file/local_tree.dart';
import 'package:pyrite_ide/core/services/message/ide_message.dart';
import 'package:pyrite_ide/core/services/project/private_path.dart';
import 'package:pyrite_ide/core/services/settings.dart';
import 'package:pyrite_ide/core/utils/display_path.dart';
import 'package:pyrite_ide/shared/studio_text.dart';
import 'package:responsive_framework/responsive_framework.dart';
import 'package:super_tree/super_tree.dart';
import 'package:tabbed_view/tabbed_view.dart';

final _boardUploadPath = path.Context(style: path.Style.posix);
final _windowsUploadSourcePath = path.Context(style: path.Style.windows);
final _windowsAbsoluteSourcePath = RegExp(r'^(?:[A-Za-z]:[\\/]|\\\\)');

@visibleForTesting
String buildBoardUploadTargetPath({
  required String sourcePath,
  required String? boardFolderPath,
}) {
  final folder = boardFolderPath == null || boardFolderPath.isEmpty
      ? "/"
      : boardFolderPath;
  return _boardUploadPath.join(folder, _localSourceBasename(sourcePath));
}

String _localSourceBasename(String sourcePath) {
  if (_windowsAbsoluteSourcePath.hasMatch(sourcePath)) {
    return _windowsUploadSourcePath.basename(sourcePath);
  }

  return path.basename(sourcePath);
}

class FileNotifier extends StateNotifier<Directory?> {
  final Ref ref;
  FileNotifier(this.ref) : super(null);

  /// Reads a local file's text for the transfer paths.
  ///
  /// Indirection rather than a direct [local.getFileContent] call so a widget
  /// test can drive an upload without waiting on real file I/O, which the
  /// fake-async zone widget tests run in cannot complete on its own.
  @visibleForTesting
  Future<String> Function(String path) localTextReader = local.getFileContent;

  void setDirectory(Directory dir) {
    state = dir;
  }

  void closeDirectory() {
    state = null;
    ref.read(localFileItemsProvider.notifier).requestReload();
  }

  Future<Directory?> getDirectory() async {
    final String? path = await getDirectoryPath();
    final Directory? dir;
    if (path != null) {
      dir = Directory(path);
      setDirectory(dir);
      return dir;
    } else {
      return null;
    }
  }

  Future<Stream<FileSystemEntity>> getFileList({String? path}) async {
    Stream<FileSystemEntity> datas;
    if (state != null && (path == null || path == state!.path)) {
      datas = state!.list();
    } else {
      if (path != null) {
        datas = Directory(path).list();
      } else {
        datas = Stream.empty();
      }
    }
    return datas;
  }

  Future<bool> saveCurrentFile() async {
    // Follows the focused group so a split editor saves the tab the user is
    // looking at rather than whichever group happens to be the primary one.
    final TabData? nowTab = ref
        .read(activeEditorControllerProvider)
        .selectedTab;
    return saveTab(nowTab);
  }

  /// Persists the given tab's editor content to its backing store.
  ///
  /// Unlike [saveCurrentFile] this does not depend on which tab is currently
  /// selected, so closing a background dirty tab can save exactly that tab.
  ///
  /// Returns true when the content reached the backing store (or there was
  /// nothing to persist), and false when the save was abandoned: the tab is
  /// read-only, or the user cancelled the prompt about an external overwrite.
  /// Callers that close the tab or report success must honour it.
  Future<bool> saveTab(TabData? tab) async {
    final value = tab?.value;
    if (value is! TabDataValue || value.type != "file") return true;
    // Read-only tabs hold a display-only buffer -- oversized content, binary
    // bytes, or a decode the editor cannot re-encode. Writing it back would
    // replace the file with something it never contained.
    if (value.editorController?.readOnly == true) return false;
    final controller = value.editorController!;
    if (value.isBoardFile == true && value.boardFilePath != null) {
      // Serial writes can take seconds, so the text has to be snapshotted
      // before handing it to the port: anything typed while the transfer runs
      // is not part of what was written.
      final text = controller.text;
      await ref.read(boardProvider).ops.writeFile(value.boardFilePath!, text);
      ref.read(boardFileItemsProvider.notifier).buildRootFileListItems();
      ref.read(tabbedViewControllerProvider.notifier).afterFileSave(tab!, text);
      return true;
    }
    // Writing here would silently discard whatever another program put in the
    // file while it was open. Ask first, and honour a cancel by not writing at
    // all -- including not claiming the save succeeded.
    final context = appContext;
    if (context != null &&
        context.mounted &&
        !await ref
            .read(tabbedViewControllerProvider.notifier)
            .confirmSaveOverwritesExternalChange(context, tab!)) {
      return false;
    }
    // The reconcile may have replaced the buffer (the user picked "reload");
    // whatever it holds now is what this save persists.
    final text = controller.text;
    await writeTabText(value, text);
    // Saving `.gitignore` rewrites which rows of the local pane are hidden
    // and dimmed; the file itself was already in the tree, so nothing else
    // about this save changes it.
    if (local.isGitIgnoreFilePath(value.file!.path)) {
      await ref.read(localFileItemsProvider.notifier).buildRootFileListItems();
    }
    ref.read(tabbedViewControllerProvider.notifier).afterFileSave(tab!, text);
    return true;
  }

  /// Saves the tab behind [filePath] and reports whether a transfer may go on.
  ///
  /// A transfer dialog compares one specific document with the device, but the
  /// focused tab can be a different one -- Ctrl+U acts on the file tree, not on
  /// the editor. Resolving the tab by path keeps the bytes a transfer moves in
  /// step with what the dialog showed, and the save path supplies the file's
  /// own encoding, byte order mark and external-change confirmation.
  ///
  /// Returns true when the file is not open or the save completed, and false
  /// when it was refused, so callers abort instead of moving stale bytes.
  Future<bool> saveTabForPath(String filePath) async {
    final tab = ref
        .read(tabbedViewControllerProvider.notifier)
        .findFileTab(filePath);
    if (tab == null) return true;
    return saveTab(tab);
  }

  /// Writes [text] to the local file behind [value], in the encoding the file
  /// was opened with.
  ///
  /// Separate from [saveTab] so a test can pause the write and check what a
  /// keystroke during an in-flight save does to the tab's saved state.
  @visibleForTesting
  Future<void> writeTabText(TabDataValue value, String text) async {
    final file = value.file!;
    // Write the encoding the file was opened with. Dart's default UTF-8
    // writer would transcode a GBK buffer and drop a UTF-16 byte order
    // mark, turning a save into silent data corruption.
    if (value.encoding == null && !value.byteOrderMark) {
      // Flush like the encoded branch below: whether a save survives a
      // crash must not depend on which character set the file happens to
      // use.
      await file.writeAsString(text, flush: true);
    } else {
      await file.writeAsBytes(
        encodeFileText(
          text,
          encoding: value.encoding,
          byteOrderMark: value.byteOrderMark,
        ),
        flush: true,
      );
    }
  }

  void saveCurrentFileAs() async {
    final TabData? nowTab = ref
        .read(activeEditorControllerProvider)
        .selectedTab;
    final value = nowTab?.value;
    if (value is TabDataValue && value.type == "file") {
      // The text handed to the dialog is the text that gets written; keep the
      // same value as the saved baseline rather than re-reading the buffer.
      final text = value.editorController!.text;
      final savedPath = await utils.sysSaveAs(
        text,
        encoding: value.encoding,
        byteOrderMark: value.byteOrderMark,
      );
      if (savedPath == null) return;
      // Only clear the tab when the copy landed back on the file the tab is
      // editing. "Save as" to a new path leaves the original file untouched,
      // so marking it clean here would drop the user's edits on close.
      if (canonicalLocalPath(savedPath) == value.filePath) {
        ref
            .read(tabbedViewControllerProvider.notifier)
            .afterFileSave(nowTab!, text);
      } else {
        ref.read(localFileItemsProvider.notifier).buildRootFileListItems();
        ref
            .read(ideMessageProvider.notifier)
            .success(
              translateWithReplacements(ref, I18nKey.editorFileSavedAs, {
                'path': displayPathName(savedPath),
              }),
            );
      }
    }
  }

  Future<String> createFile(String filePath) async {
    final file = File(filePath);
    await file.create();

    final parentDir = path.dirname(filePath);
    final parentNode = ref
        .read(localFileTreeViewControllerProvider)
        .findNodeById(parentDir);

    if (parentNode != null) {
      ref
          .read(localFileTreeViewControllerProvider)
          .addChild(
            parentNode,
            TreeNode(id: filePath, data: FileItem(path.basename(filePath))),
          );
    } else {
      ref
          .read(localFileTreeViewControllerProvider)
          .addRoot(
            TreeNode(id: filePath, data: FileItem(path.basename(filePath))),
          );
    }
    return filePath;
  }

  /// Creates [filePath] and starts an inline rename so the user can name the
  /// new file right away instead of renaming it from the context menu later.
  Future<String> createFileAndStartRename(String filePath) async {
    final createdPath = await createFile(filePath);
    final controller = ref.read(localFileTreeViewControllerProvider);
    controller.setSelectedNodeId(createdPath);
    controller.setRenamingNodeId(createdPath);
    return createdPath;
  }

  Future<String> createFolder(String folderPath) async {
    final dir = Directory(folderPath);
    await dir.create();

    final parentDir = path.dirname(folderPath);
    final parentNode = ref
        .read(localFileTreeViewControllerProvider)
        .findNodeById(parentDir);

    if (parentNode != null) {
      ref
          .read(localFileTreeViewControllerProvider)
          .addChild(
            parentNode,
            TreeNode(
              id: folderPath,
              canLoadChildren: true,
              data: FolderItem(path.basename(folderPath)),
            ),
          );
    } else {
      ref
          .read(localFileTreeViewControllerProvider)
          .addRoot(
            TreeNode(
              id: folderPath,
              canLoadChildren: true,
              data: FolderItem(path.basename(folderPath)),
            ),
          );
    }
    return folderPath;
  }

  /// Creates [folderPath] and starts an inline rename so the user can name
  /// the new folder right away instead of renaming it from the context menu
  /// later.
  Future<String> createFolderAndStartRename(String folderPath) async {
    final createdPath = await createFolder(folderPath);
    final controller = ref.read(localFileTreeViewControllerProvider);
    controller.setSelectedNodeId(createdPath);
    controller.setRenamingNodeId(createdPath);
    return createdPath;
  }

  TreeNode<FileSystemItem>? getFocusFileNode() {
    return getFocusFileNodeFromProvider(
      ref,
      localFileTreeViewControllerProvider,
    );
  }

  TreeNode<FileSystemItem>? getFocusFolderNode() {
    return getFocusFolderNodeFromProvider(
      ref,
      localFileTreeViewControllerProvider,
    );
  }

  List<TreeNode<FileSystemItem>> getSelectedNodes({bool topLevelOnly = true}) {
    return getSelectedNodesFromProvider(
      ref,
      localFileTreeViewControllerProvider,
      topLevelOnly: topLevelOnly,
    );
  }

  Future<void> deleteSelectedLocalItems(BuildContext context) async {
    final nodes = getSelectedNodes();
    if (nodes.isEmpty) {
      showEditorMessage(
        context,
        translateWithReplacements(ref, I18nKey.fileMessageSelectLocalItem),
      );
      return;
    }

    try {
      for (final node in nodes) {
        if (node.data is FolderItem) {
          await local.deleteDir(node.id);
        } else {
          await local.deleteFile(node.id);
        }
      }
    } finally {
      // Deleted rows leave the pane through a reload, and a batch that fails
      // part way still deleted the paths it got through — hence `finally`.
      await ref.read(localFileItemsProvider.notifier).buildRootFileListItems();
    }
    if (context.mounted) {
      showEditorMessage(
        context,
        translateWithReplacements(ref, I18nKey.fileMessageDeletedLocalItems, {
          'count': nodes.length.toString(),
        }),
      );
    }
  }

  Future<void> uploadSelectedLocalItems(
    BuildContext context, {
    String? boardFolderPath,
  }) async {
    final nodes = getSelectedNodes();
    if (nodes.isEmpty) {
      showEditorMessage(
        context,
        translateWithReplacements(ref, I18nKey.fileMessageSelectLocalItem),
      );
      return;
    }
    showDeviceRequestPending(context, ref);

    final boardFolderTarget =
        boardFolderPath ?? ref.read(boardProvider).getFocusFolderNode()?.id;

    // Upload pre-flight: sum what the batch will move and fail *before* any
    // file is written when the device reports too little free space. The check
    // silently degrades when the port has no usable statvfs.
    final ignore = await _uploadIgnoreFilter();
    if (!context.mounted) return;
    final passedPreflight = await _preflightUpload(context, [
      for (final node in nodes)
        if (isSafeLocalTransferPath(node.id) &&
            !isProjectPrivatePath(
              buildBoardUploadTargetPath(
                sourcePath: node.id,
                boardFolderPath: boardFolderTarget,
              ),
            ))
          node.id,
    ], ignore: ignore);
    if (passedPreflight == null) return;

    final progressNotifier = ref.read(fileTransferProgressProvider.notifier);
    final cancelToken = progressNotifier.beginCancelToken();
    FileConflictAction? conflictPolicy;
    var uploaded = 0;
    var skipped = 0;
    final transferredFiles = <String>[];
    final transferredFolders = <String>[];

    try {
      for (var i = 0; i < nodes.length; i++) {
        throwIfTransferCancelled(cancelToken);
        final node = nodes[i];
        final targetPath = buildBoardUploadTargetPath(
          sourcePath: node.id,
          boardFolderPath: boardFolderTarget,
        );
        if (!isSafeLocalTransferPath(node.id) ||
            isProjectPrivatePath(targetPath)) {
          skipped++;
          continue;
        }
        final isFolder = node.data is FolderItem;
        // The existence probe already carries the board bytes for files;
        // comparing them up front skips identical files without a dialog.
        final existingBoardBytes = isFolder
            ? null
            : await _boardFileBytesOrNull(targetPath);
        final exists = isFolder
            ? await _boardFolderExists(targetPath)
            : existingBoardBytes != null;
        if (exists) {
          if (existingBoardBytes != null &&
              bytesIdentical(
                await File(node.id).readAsBytes(),
                existingBoardBytes,
              )) {
            skipped++;
            continue;
          }
          if (!context.mounted) return;
          final canShowDiff = node.data is! FolderItem;
          final action = await _resolveConflict(
            context,
            policy: conflictPolicy,
            sourcePath: node.id,
            targetPath: targetPath,
            isUpload: true,
            canShowDiff: canShowDiff,
          );
          switch (action) {
            case FileConflictAction.cancel:
              if (context.mounted) {
                showEditorMessage(
                  context,
                  translateWithReplacements(
                    ref,
                    I18nKey.fileMessageCanceledUpload,
                  ),
                );
              }
              return;
            case FileConflictAction.showDiff:
              if (!canShowDiff) {
                if (context.mounted) {
                  showEditorMessage(
                    context,
                    translateWithReplacements(
                      ref,
                      I18nKey.fileMessageCannotShowFolderDiff,
                    ),
                  );
                }
                return;
              }
              if (!context.mounted) return;
              final shown = await _showUploadDiff(
                context,
                sourcePath: node.id,
                targetPath: targetPath,
              );
              if (!shown) {
                if (context.mounted) {
                  showEditorMessage(
                    context,
                    translateWithReplacements(
                      ref,
                      I18nKey.fileMessageCannotShowDiff,
                    ),
                  );
                }
              }
              return;
            case FileConflictAction.skip:
              skipped++;
              continue;
            case FileConflictAction.skipAll:
              conflictPolicy = FileConflictAction.skipAll;
              skipped++;
              continue;
            case FileConflictAction.overwriteAll:
              conflictPolicy = FileConflictAction.overwriteAll;
              break;
            case FileConflictAction.overwrite:
              break;
          }
          if (node.data is FolderItem) {
            if (!await ref
                .read(boardProvider)
                .ops
                .prepareBoardFolderOverwrite(targetPath)) {
              skipped++;
              continue;
            }
          } else {
            await ref.read(boardProvider).ops.deleteFile(targetPath);
          }
        }

        if (node.data is FolderItem) {
          skipped += await ref
              .read(boardProvider)
              .transfer
              .uploadFolder(
                node.id,
                targetPath,
                cancel: cancelToken,
                preflightSpace: false,
                ignore: ignore,
              );
          transferredFolders.add(targetPath);
        } else {
          if (!isSafeLocalTransferPath(node.id)) {
            skipped++;
            continue;
          }
          final bytes = await File(node.id).readAsBytes();
          if (!isSafeLocalTransferPath(node.id)) {
            skipped++;
            continue;
          }
          ref
              .read(fileTransferProgressProvider.notifier)
              .start(
                direction: FileTransferDirection.upload,
                scope: FileTransferScope.file,
                totalFiles: nodes.length,
                message: translateWithReplacements(
                  ref,
                  I18nKey.fileTransferPrepareUploadFile,
                ),
              );
          await ref
              .read(boardProvider)
              .ops
              .writeFileBytesWithProgress(
                targetPath,
                bytes,
                currentFile: node.id,
                index: i + 1,
                totalFiles: nodes.length,
              );
          transferredFiles.add(targetPath);
        }
        uploaded++;
        // Each file shows up on the board as it lands: a batch that is
        // cancelled or fails half way must not leave the pane describing the
        // state it had before the upload started.
        ref
            .read(boardFileItemsProvider.notifier)
            .notePathAdded(targetPath, isFolder: node.data is FolderItem);
      }

      ref.read(boardFileItemsProvider.notifier).buildRootFileListItems();
      ref
          .read(fileTransferProgressProvider.notifier)
          .complete(
            message: translateWithReplacements(
              ref,
              I18nKey.fileMessageUploadComplete,
              {'done': uploaded.toString(), 'skipped': skipped.toString()},
            ),
          );
      if (context.mounted) {
        showEditorMessage(
          context,
          translateWithReplacements(ref, I18nKey.fileMessageUploadComplete, {
            'done': uploaded.toString(),
            'skipped': skipped.toString(),
          }),
        );
      }
    } on FileTransferCancelledException {
      progressNotifier.cancelledByUser();
      ref.read(boardFileItemsProvider.notifier).buildRootFileListItems();
      if (context.mounted) {
        showEditorMessage(
          context,
          '${translate(ref, I18nKey.fileMessageCanceledUpload)}'
          '${translateWithReplacements(ref, I18nKey.fileTransferProgressSuffix, {'done': '$uploaded', 'skipped': '$skipped'})}',
        );
      }
    } catch (error) {
      ref
          .read(fileTransferProgressProvider.notifier)
          .fail(
            translateWithReplacements(ref, I18nKey.fileMessageUploadFailed, {
              'error': error.toString(),
            }),
          );
      rethrow;
    } finally {
      ref
          .read(tabbedViewControllerProvider.notifier)
          .warnOpenFilesOverwritten(
            boardFiles: true,
            filePaths: transferredFiles,
            folderPaths: transferredFolders,
          );
    }
  }

  Future<void> uploadLocalPaths(
    BuildContext context,
    List<String> sourcePaths, {
    String? boardFolderPath,
  }) async {
    if (sourcePaths.isEmpty) return;
    showDeviceRequestPending(context, ref);

    final boardFolderTarget =
        boardFolderPath ?? ref.read(boardProvider).getFocusFolderNode()?.id;

    final ignore = await _uploadIgnoreFilter();
    if (!context.mounted) return;
    final budget = await _preflightUpload(context, [
      for (final sourcePath in sourcePaths)
        if (isSafeLocalTransferPath(sourcePath) &&
            !isProjectPrivatePath(
              buildBoardUploadTargetPath(
                sourcePath: sourcePath,
                boardFolderPath: boardFolderTarget,
              ),
            ))
          sourcePath,
    ], ignore: ignore);
    if (budget == null) return;

    final progressNotifier = ref.read(fileTransferProgressProvider.notifier);
    final cancelToken = progressNotifier.beginCancelToken();
    FileConflictAction? conflictPolicy;
    var uploaded = 0;
    var skipped = 0;
    final transferredFiles = <String>[];
    final transferredFolders = <String>[];

    try {
      for (var i = 0; i < sourcePaths.length; i++) {
        throwIfTransferCancelled(cancelToken);
        final sourcePath = sourcePaths[i];
        final isFolder = await Directory(sourcePath).exists();
        final targetPath = buildBoardUploadTargetPath(
          sourcePath: sourcePath,
          boardFolderPath: boardFolderTarget,
        );
        if (!isSafeLocalTransferPath(sourcePath) ||
            isProjectPrivatePath(targetPath)) {
          skipped++;
          continue;
        }
        // The existence probe already carries the board bytes for files;
        // comparing them up front skips identical files without a dialog.
        final existingBoardBytes = isFolder
            ? null
            : await _boardFileBytesOrNull(targetPath);
        final exists = isFolder
            ? await _boardFolderExists(targetPath)
            : existingBoardBytes != null;
        if (exists) {
          if (existingBoardBytes != null &&
              bytesIdentical(
                await File(sourcePath).readAsBytes(),
                existingBoardBytes,
              )) {
            skipped++;
            continue;
          }
          if (!context.mounted) return;
          final action = await _resolveConflict(
            context,
            policy: conflictPolicy,
            sourcePath: sourcePath,
            targetPath: targetPath,
            isUpload: true,
          );
          switch (action) {
            case FileConflictAction.cancel:
              if (context.mounted) {
                showEditorMessage(
                  context,
                  translateWithReplacements(
                    ref,
                    I18nKey.fileMessageCanceledUpload,
                  ),
                );
              }
              return;
            case FileConflictAction.showDiff:
              if (context.mounted) {
                showEditorMessage(
                  context,
                  translateWithReplacements(
                    ref,
                    I18nKey.fileMessageCannotShowDiff,
                  ),
                );
              }
              return;
            case FileConflictAction.skip:
              skipped++;
              continue;
            case FileConflictAction.skipAll:
              conflictPolicy = FileConflictAction.skipAll;
              skipped++;
              continue;
            case FileConflictAction.overwriteAll:
              conflictPolicy = FileConflictAction.overwriteAll;
              break;
            case FileConflictAction.overwrite:
              break;
          }
          if (isFolder) {
            if (!await ref
                .read(boardProvider)
                .ops
                .prepareBoardFolderOverwrite(targetPath)) {
              skipped++;
              continue;
            }
          } else {
            await ref.read(boardProvider).ops.deleteFile(targetPath);
          }
        }

        if (isFolder) {
          skipped += await ref
              .read(boardProvider)
              .transfer
              .uploadFolder(
                sourcePath,
                targetPath,
                cancel: cancelToken,
                preflightSpace: false,
                ignore: ignore,
              );
          transferredFolders.add(targetPath);
        } else {
          if (!isSafeLocalTransferPath(sourcePath)) {
            skipped++;
            continue;
          }
          final bytes = await File(sourcePath).readAsBytes();
          if (!isSafeLocalTransferPath(sourcePath)) {
            skipped++;
            continue;
          }
          ref
              .read(fileTransferProgressProvider.notifier)
              .start(
                direction: FileTransferDirection.upload,
                scope: FileTransferScope.file,
                totalFiles: sourcePaths.length,
                message: translateWithReplacements(
                  ref,
                  I18nKey.fileTransferPrepareUploadFile,
                ),
              );
          await ref
              .read(boardProvider)
              .ops
              .writeFileBytesWithProgress(
                targetPath,
                bytes,
                currentFile: sourcePath,
                index: i + 1,
                totalFiles: sourcePaths.length,
              );
          transferredFiles.add(targetPath);
        }
        uploaded++;
        // Inserted as it lands rather than only at the end of the batch, so a
        // cancelled or failed upload still leaves the pane truthful.
        ref
            .read(boardFileItemsProvider.notifier)
            .notePathAdded(targetPath, isFolder: isFolder);
      }

      ref.read(boardFileItemsProvider.notifier).buildRootFileListItems();
      ref
          .read(fileTransferProgressProvider.notifier)
          .complete(
            message: translateWithReplacements(
              ref,
              I18nKey.fileMessageUploadComplete,
              {'done': uploaded.toString(), 'skipped': skipped.toString()},
            ),
          );
      if (context.mounted) {
        showEditorMessage(
          context,
          translateWithReplacements(ref, I18nKey.fileMessageUploadComplete, {
            'done': uploaded.toString(),
            'skipped': skipped.toString(),
          }),
        );
      }
    } on FileTransferCancelledException {
      progressNotifier.cancelledByUser();
      ref.read(boardFileItemsProvider.notifier).buildRootFileListItems();
      if (context.mounted) {
        showEditorMessage(
          context,
          '${translate(ref, I18nKey.fileMessageCanceledUpload)}'
          '${translateWithReplacements(ref, I18nKey.fileTransferProgressSuffix, {'done': '$uploaded', 'skipped': '$skipped'})}',
        );
      }
    } catch (error) {
      ref
          .read(fileTransferProgressProvider.notifier)
          .fail(
            translateWithReplacements(ref, I18nKey.fileMessageUploadFailed, {
              'error': error.toString(),
            }),
          );
      rethrow;
    } finally {
      ref
          .read(tabbedViewControllerProvider.notifier)
          .warnOpenFilesOverwritten(
            boardFiles: true,
            filePaths: transferredFiles,
            folderPaths: transferredFolders,
          );
    }
  }

  Future<void> importExternalPaths(
    BuildContext context,
    List<String> sourcePaths, {
    String? localFolderPath,
  }) async {
    if (sourcePaths.isEmpty) return;
    final localWorkspace = state;
    if (localWorkspace == null) {
      showEditorMessage(
        context,
        translateWithReplacements(ref, I18nKey.fileMessageOpenLocalProject),
      );
      return;
    }

    final localFolderTarget = localFolderPath ?? getFocusFolderNode()?.id;
    final targetFolder = localFolderTarget ?? localWorkspace.path;
    if (!isSafeLocalTransferPath(targetFolder)) return;
    FileConflictAction? conflictPolicy;
    var imported = 0;
    var skipped = 0;

    ref
        .read(fileTransferProgressProvider.notifier)
        .start(
          direction: FileTransferDirection.download,
          scope: FileTransferScope.folder,
          totalFiles: sourcePaths.length,
          message: translateWithReplacements(
            ref,
            I18nKey.fileTransferPrepareImportFile,
          ),
        );

    try {
      for (var i = 0; i < sourcePaths.length; i++) {
        final sourcePath = sourcePaths[i];
        if (!isSafeLocalTransferPath(sourcePath)) {
          skipped++;
          continue;
        }
        final sourceDir = Directory(sourcePath);
        final isFolder = await sourceDir.exists();
        final targetPath = path.join(targetFolder, path.basename(sourcePath));
        if (!isSafeLocalTransferPath(targetPath)) {
          skipped++;
          continue;
        }
        final exists = isFolder
            ? await Directory(targetPath).exists()
            : await File(targetPath).exists();
        if (exists) {
          if (!context.mounted) return;
          final action = await _resolveConflict(
            context,
            policy: conflictPolicy,
            sourcePath: sourcePath,
            targetPath: targetPath,
            isUpload: false,
          );
          switch (action) {
            case FileConflictAction.cancel:
              if (context.mounted) {
                showEditorMessage(
                  context,
                  translateWithReplacements(
                    ref,
                    I18nKey.fileMessageCanceledImport,
                  ),
                );
              }
              return;
            case FileConflictAction.showDiff:
              if (context.mounted) {
                showEditorMessage(
                  context,
                  translateWithReplacements(
                    ref,
                    I18nKey.fileMessageCannotShowDiff,
                  ),
                );
              }
              return;
            case FileConflictAction.skip:
              skipped++;
              continue;
            case FileConflictAction.skipAll:
              conflictPolicy = FileConflictAction.skipAll;
              skipped++;
              continue;
            case FileConflictAction.overwriteAll:
              conflictPolicy = FileConflictAction.overwriteAll;
              break;
            case FileConflictAction.overwrite:
              break;
          }
          await _deleteLocalPath(targetPath);
        }

        ref
            .read(fileTransferProgressProvider.notifier)
            .startFile(
              file: sourcePath,
              index: i + 1,
              totalFiles: sourcePaths.length,
              bytesTotal: 0,
            );
        if (isFolder) {
          await _copyDirectory(sourceDir, Directory(targetPath));
        } else {
          if (!isSafeLocalTransferPath(targetPath) ||
              !isSafeLocalTransferPath(sourcePath)) {
            skipped++;
            continue;
          }
          final targetFile = File(targetPath);
          await targetFile.parent.create(recursive: true);
          if (!isSafeLocalTransferPath(targetPath) ||
              !isSafeLocalTransferPath(sourcePath)) {
            skipped++;
            continue;
          }
          await File(sourcePath).copy(targetPath);
        }
        imported++;
        // The row appears as the copy lands; the reload below still settles
        // names, order and git-ignored styling for everything already on
        // screen.
        await ref
            .read(localFileItemsProvider.notifier)
            .notePathAdded(targetPath, isFolder: isFolder);
      }

      ref.read(localFileItemsProvider.notifier).buildRootFileListItems();
      ref
          .read(fileTransferProgressProvider.notifier)
          .complete(
            message: translateWithReplacements(
              ref,
              I18nKey.fileMessageImportComplete,
              {'done': imported.toString(), 'skipped': skipped.toString()},
            ),
          );
      if (context.mounted) {
        showEditorMessage(
          context,
          translateWithReplacements(ref, I18nKey.fileMessageImportComplete, {
            'done': imported.toString(),
            'skipped': skipped.toString(),
          }),
        );
      }
    } catch (error) {
      ref
          .read(fileTransferProgressProvider.notifier)
          .fail(
            translateWithReplacements(ref, I18nKey.fileMessageImportFailed, {
              'error': error.toString(),
            }),
          );
      rethrow;
    }
  }

  Future<void> moveLocalNodes(
    BuildContext context,
    List<TreeNode<FileSystemItem>> nodes,
    String targetFolder,
  ) async {
    final movableNodes = nodes
        .where((node) => !_isLocalNodeAlreadyInTargetFolder(node, targetFolder))
        .toList(growable: false);
    if (movableNodes.isEmpty) return;
    if (!isSafeLocalTransferPath(targetFolder)) return;
    if (!await Directory(targetFolder).exists()) {
      if (context.mounted) {
        showEditorMessage(
          context,
          translateWithReplacements(
            ref,
            I18nKey.fileMessageTargetFolderMissing,
            {'path': displayPathName(targetFolder)},
          ),
        );
      }
      return;
    }

    FileConflictAction? conflictPolicy;
    var moved = 0;
    var skipped = 0;
    ref
        .read(fileTransferProgressProvider.notifier)
        .start(
          direction: FileTransferDirection.move,
          scope: movableNodes.any((node) => node.data is FolderItem)
              ? FileTransferScope.folder
              : FileTransferScope.file,
          totalFiles: movableNodes.length,
          message: translateWithReplacements(
            ref,
            I18nKey.fileTransferPrepareMoveFile,
          ),
        );

    try {
      for (var i = 0; i < movableNodes.length; i++) {
        final node = movableNodes[i];
        final sourcePath = node.id;
        if (!isSafeLocalTransferPath(sourcePath)) {
          skipped++;
          continue;
        }
        final targetPath = path.join(targetFolder, path.basename(sourcePath));
        if (!isSafeLocalTransferPath(targetPath)) {
          skipped++;
          continue;
        }
        if (path.equals(sourcePath, targetPath)) {
          skipped++;
          continue;
        }
        if (node.data is FolderItem &&
            _isLocalPathInside(targetFolder, sourcePath)) {
          if (context.mounted) {
            showEditorMessage(
              context,
              translateWithReplacements(
                ref,
                I18nKey.fileMessageCannotMoveFolderIntoSelf,
              ),
            );
          }
          skipped++;
          continue;
        }

        final isFolder = node.data is FolderItem;
        // 只移动部分内容会使目录下未移动的编辑器标签也被重定位。
        if (isFolder && await _containsProjectPrivatePath(sourcePath)) {
          skipped++;
          continue;
        }

        final targetExists =
            await FileSystemEntity.type(targetPath) !=
            FileSystemEntityType.notFound;
        if (targetExists) {
          if (!context.mounted) return;
          final action = await _resolveConflict(
            context,
            policy: conflictPolicy,
            sourcePath: sourcePath,
            targetPath: targetPath,
            isUpload: false,
          );
          switch (action) {
            case FileConflictAction.cancel:
              if (context.mounted) {
                showEditorMessage(
                  context,
                  translateWithReplacements(
                    ref,
                    I18nKey.fileMessageCanceledMove,
                  ),
                );
              }
              return;
            case FileConflictAction.showDiff:
              if (context.mounted) {
                showEditorMessage(
                  context,
                  translateWithReplacements(
                    ref,
                    I18nKey.fileMessageCannotShowMoveDiff,
                  ),
                );
              }
              return;
            case FileConflictAction.skip:
              skipped++;
              continue;
            case FileConflictAction.skipAll:
              conflictPolicy = FileConflictAction.skipAll;
              skipped++;
              continue;
            case FileConflictAction.overwriteAll:
              conflictPolicy = FileConflictAction.overwriteAll;
              break;
            case FileConflictAction.overwrite:
              break;
          }
          if (await _containsProjectPrivatePath(targetPath)) {
            skipped++;
            continue;
          }
          await _deleteLocalPath(targetPath);
        }

        ref
            .read(fileTransferProgressProvider.notifier)
            .startFile(
              file: sourcePath,
              index: i + 1,
              totalFiles: movableNodes.length,
              bytesTotal: 0,
            );
        if (isFolder) {
          await Directory(sourcePath).rename(targetPath);
        } else {
          await File(sourcePath).rename(targetPath);
        }
        // The bytes moved, so every tab under the old path -- a file's own tab
        // or the tabs of a folder's descendants -- now names a path that no
        // longer exists. Rebase them before the next node so a partial batch
        // still leaves the completed moves consistent, and a save cannot
        // recreate the old location.
        ref
            .read(tabbedViewControllerProvider.notifier)
            .renameLocalOpenPath(sourcePath, targetPath);
        moved++;
        // A move is a removal and an insertion at once, which an in-place row
        // update cannot express; the reload coalesces every move in the batch
        // into one walk.
        ref.read(localFileItemsProvider.notifier).requestReload();
      }

      ref.read(localFileItemsProvider.notifier).buildRootFileListItems();
      ref
          .read(fileTransferProgressProvider.notifier)
          .complete(
            message: translateWithReplacements(
              ref,
              I18nKey.fileMessageMoveComplete,
              {'done': moved.toString(), 'skipped': skipped.toString()},
            ),
          );
      if (context.mounted) {
        showEditorMessage(
          context,
          translateWithReplacements(ref, I18nKey.fileMessageMoveComplete, {
            'done': moved.toString(),
            'skipped': skipped.toString(),
          }),
        );
      }
    } catch (error) {
      ref
          .read(fileTransferProgressProvider.notifier)
          .fail(
            translateWithReplacements(ref, I18nKey.fileMessageMoveFailed, {
              'error': error.toString(),
            }),
          );
      rethrow;
    }
  }

  /// `.pyrsyncignore` bound to the open workspace, or `null` when none is open.
  ///
  /// Every folder upload resolves it once, so the ignore list means the same
  /// thing whether the user syncs the workspace or uploads a folder by hand.
  /// A single explicitly selected file is still transferred: the list describes
  /// trees, not one deliberate action.
  Future<SyncIgnoreFilter?> _uploadIgnoreFilter() async {
    final root = ref.read(fileProvider)?.path;
    if (root == null) return null;
    return loadSyncIgnoreFilter(root);
  }

  /// Runs the upload space pre-flight for [localPaths].
  ///
  /// Returns the budget on success/graceful degradation, or `null` when the
  /// check failed and the caller must abort: the failure message is already in
  /// the progress area and a snack bar so no silent swallow happens.
  ///
  /// The required size is accumulated across the whole batch ("批量时累加总
  /// 大小") so a batch that individually fits but collectively does not is
  /// rejected before the first write. Files covered by [ignore] are excluded
  /// from the sum because the upload will not transfer them either.
  Future<SpaceBudgetResult?> _preflightUpload(
    BuildContext context,
    List<String> localPaths, {
    SyncIgnoreFilter? ignore,
  }) async {
    final ops = ref.read(boardProvider).ops;
    String translateBudget(
      I18nKey key, [
      Map<String, String> replacements = const {},
    ]) => translateWithReplacements(ref, key, replacements);
    final int requiredBytes;
    try {
      requiredBytes = await ops.localTransferSize(localPaths, ignore: ignore);
    } catch (error) {
      // Size probing is part of the pre-flight only; failing to size a path is
      // not a reason to block the upload, but it must be visible in the log.
      debugPrint('[file] upload pre-flight size probe failed: $error');
      return checkSpaceBudget(null, 0, translate: translateBudget);
    }
    if (requiredBytes <= 0) {
      return checkSpaceBudget(null, 0, translate: translateBudget);
    }

    final budget = await ops.preflightUploadSpace(requiredBytes);
    if (budget.status == SpaceBudgetStatus.insufficient) {
      ref.read(fileTransferProgressProvider.notifier).fail(budget.message);
      if (context.mounted) {
        showIdeError(context, budget.message);
      }
      return null;
    }
    if (budget.status == SpaceBudgetStatus.unknown) {
      debugPrint('[file] upload pre-flight skipped: ${budget.message}');
    }
    return budget;
  }

  Future<void> _deleteLocalPath(String targetPath) async {
    if (!isSafeLocalTransferPath(targetPath)) throw StateError('无法安全覆盖目标路径');
    await _deleteLocalTreePreservingPrivate(targetPath);
  }

  /// 覆盖时留下私有目录和它的祖先，只删除链接本身，不进入链接指向的目录。
  Future<bool> _deleteLocalTreePreservingPrivate(String targetPath) async {
    if (isProjectPrivatePath(targetPath)) return true;
    final type = await FileSystemEntity.type(targetPath, followLinks: false);
    if (type == FileSystemEntityType.notFound) return false;
    if (type == FileSystemEntityType.link) {
      await Link(targetPath).delete();
      return false;
    }
    if (type != FileSystemEntityType.directory) {
      await File(targetPath).delete();
      return false;
    }
    var preserved = false;
    await for (final child in Directory(targetPath).list(followLinks: false)) {
      if (await _deleteLocalTreePreservingPrivate(child.path)) {
        preserved = true;
      }
    }
    if (!preserved) {
      await Directory(targetPath).delete();
    }
    return preserved;
  }

  Future<bool> _containsProjectPrivatePath(String targetPath) async {
    if (isProjectPrivatePath(targetPath)) return true;
    final type = await FileSystemEntity.type(targetPath, followLinks: false);
    if (type != FileSystemEntityType.directory) return false;
    try {
      await for (final entity in Directory(
        targetPath,
      ).list(recursive: true, followLinks: false)) {
        if (isProjectPrivatePath(entity.path)) return true;
      }
    } on FileSystemException {
      return true;
    }
    return false;
  }

  bool _isLocalPathInside(String childPath, String parentPath) {
    final normalizedChild = path.normalize(path.absolute(childPath));
    final normalizedParent = path.normalize(path.absolute(parentPath));
    return path.isWithin(normalizedParent, normalizedChild) ||
        path.equals(normalizedParent, normalizedChild);
  }

  bool _isLocalNodeAlreadyInTargetFolder(
    TreeNode<FileSystemItem> node,
    String targetFolder,
  ) {
    final sourceParent = path.normalize(path.absolute(path.dirname(node.id)));
    final target = path.normalize(path.absolute(targetFolder));
    return path.equals(sourceParent, target);
  }

  Future<void> _copyDirectory(Directory source, Directory target) async {
    if (!isSafeLocalTransferPath(source.path) ||
        !isSafeLocalTransferPath(target.path)) {
      return;
    }
    await target.create(recursive: true);

    Future<void> copyInto(Directory sourceDir) async {
      await for (final entity in sourceDir.list(followLinks: false)) {
        if (!isSafeLocalTransferPath(entity.path)) continue;
        final relativePath = path.relative(entity.path, from: source.path);
        if (isProjectPrivatePath(relativePath)) continue;
        final targetPath = path.join(target.path, relativePath);
        if (!isSafeLocalTransferPath(targetPath)) continue;
        final type = await FileSystemEntity.type(
          entity.path,
          followLinks: false,
        );
        if (type == FileSystemEntityType.directory) {
          final childTarget = Directory(targetPath);
          await childTarget.create(recursive: true);
          await copyInto(Directory(entity.path));
        } else if (type == FileSystemEntityType.file) {
          if (!isSafeLocalTransferPath(targetPath) ||
              !isSafeLocalTransferPath(entity.path)) {
            continue;
          }
          final targetFile = File(targetPath);
          await targetFile.parent.create(recursive: true);
          if (!isSafeLocalTransferPath(targetPath) ||
              !isSafeLocalTransferPath(entity.path)) {
            continue;
          }
          await File(entity.path).copy(targetPath);
        }
      }
    }

    await copyInto(source);
  }

  Future<bool> _boardFolderExists(String targetPath) async {
    try {
      await ref.read(boardProvider).ops.getFileList(path: targetPath);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Board file bytes, or `null` when the path is missing or unreadable.
  Future<List<int>?> _boardFileBytesOrNull(String targetPath) async {
    try {
      return await ref.read(boardProvider).ops.getFileBytes(targetPath);
    } catch (_) {
      return null;
    }
  }

  Future<FileConflictAction> _resolveConflict(
    BuildContext context, {
    required FileConflictAction? policy,
    required String sourcePath,
    required String targetPath,
    required bool isUpload,
    bool canShowDiff = false,
  }) async {
    // The conflict dialog cannot be shown once the page is gone; treating
    // that as a user cancel routes the batch through the existing cancel
    // handling instead of throwing on a dead context.
    if (!context.mounted) return FileConflictAction.cancel;
    return resolveConflict(
      context,
      policy: policy,
      sourcePath: sourcePath,
      targetPath: targetPath,
      isUpload: isUpload,
      canShowDiff: canShowDiff,
    );
  }

  Future<bool> _showUploadDiff(
    BuildContext context, {
    required String sourcePath,
    required String targetPath,
  }) async {
    late final String content;
    late final String originContent;
    try {
      content = await localTextReader(sourcePath);
      originContent = await ref
          .read(boardProvider)
          .ops
          .getFileContent(targetPath);
    } catch (_) {
      return false;
    }
    if (originContent == content) return false;

    final diff = computeDiff(originContent, content);
    if (!context.mounted) return false;
    final openedFile = await openFile(context, sourcePath);
    if (openedFile == null) return false;

    final controller = ref
        .read(editorControllerMapProvider.notifier)
        .getSelectedController();
    controller?.setGitDiffDecorations(
      addedRanges: diff.addedRanges,
      removedRanges: diff.removedRanges,
    );
    // The preview is a look at what would be uploaded, not a scratch buffer;
    // EditCore restores editability when the pending state is confirmed or
    // cancelled.
    controller?.readOnly = true;
    revealFirstDifference(controller, diff);

    final provider = pendingUploadProviderMap.putIfAbsent(
      sourcePath,
      () => StateProvider<PendingUpload?>((ref) => null),
    );
    ref.read(provider.notifier).state = PendingUpload(
      diff: diff,
      localPath: sourcePath,
      targetPath: targetPath,
      content: content,
    );

    if (context.mounted && !ResponsiveBreakpoints.of(context).isDesktop) {
      context.go('/editor');
    }
    return true;
  }

  Future<File?> openFile(BuildContext context, String id) async {
    if (context.mounted && !ResponsiveBreakpoints.of(context).isDesktop) {
      context.go('/editor');
    }

    ref.read(localFileTreeViewControllerProvider).setSelectedNodeId(id);
    final node = ref.read(localFileTreeViewControllerProvider).findNodeById(id);
    if (node == null || node.data is! FileItem) return null;
    final File file = File(id);
    if (context.mounted) {
      await ref
          .read(tabbedViewControllerProvider.notifier)
          .openFile(context, file: file);
    }
    return file;
  }

  Future<void> _uploadSelectedLocalItem(
    BuildContext context, {
    TabData? selectedTab,
  }) async {
    TreeNode<FileSystemItem>? selectedFolder;
    TreeNode<FileSystemItem>? selectedFile;
    if (selectedTab == null) {
      selectedFolder = getFocusFolderNode();
      selectedFile = getFocusFileNode();
    }

    final selected = selectedFile ?? selectedFolder;
    if (selected == null && selectedTab == null) {
      showEditorMessage(
        context,
        translateWithReplacements(ref, I18nKey.fileMessageSelectLocalItem),
      );
      return;
    }
    final selectedPath = selected?.id ?? selectedTab?.value.filePath;
    if (selectedPath != null && !isSafeLocalTransferPath(selectedPath)) {
      return;
    }

    final TreeNode<FileSystemItem>? boardFolderTarget = ref
        .read(boardProvider)
        .getFocusFolderNode();

    if (selected?.data is FileItem || selectedTab != null) {
      final String sourcePath = selected?.id ?? selectedTab!.value.filePath;
      final targetPath = buildBoardUploadTargetPath(
        sourcePath: sourcePath,
        boardFolderPath: boardFolderTarget?.id,
      );
      if (isProjectPrivatePath(targetPath)) return;

      String content;
      try {
        content = await localTextReader(sourcePath);
      } on FileSystemException {
        await _uploadLocalFileBytes(sourcePath, targetPath);
        if (context.mounted) {
          showEditorMessage(
            context,
            translateWithReplacements(
              ref,
              I18nKey.fileMessageUploadedToDevice,
              {'path': displayPathName(targetPath)},
            ),
          );
        }
        return;
      }

      String? originContent;
      try {
        originContent = await ref
            .read(boardProvider)
            .ops
            .getFileContent(targetPath);
      } catch (error) {
        debugPrint(
          '[lib/core/services/file/file_provider.dart] ignored error: $error',
        );
      }
      if (originContent != null && originContent != content) {
        final diff = computeDiff(originContent, content);

        if (ref.read(uploadConfirmStyleProvider) == 'dialog') {
          if (!context.mounted) return;
          final confirmed = await showDiffConfirmDialog(
            context,
            diff: diff,
            targetPath: targetPath,
            isUpload: true,
          );
          if (!confirmed) {
            if (context.mounted) {
              showEditorMessage(
                context,
                translateWithReplacements(
                  ref,
                  I18nKey.fileMessageCanceledUpload,
                ),
              );
            }
            return;
          }
        } else {
          if (!context.mounted) return;
          await _showUploadDiff(
            context,
            sourcePath: selected?.id ?? selectedTab!.value.filePath,
            targetPath: targetPath,
          );
          return;
        }
      }

      final encodedBytes = utf8.encode(content);
      if (!isSafeLocalTransferPath(sourcePath) ||
          isProjectPrivatePath(targetPath)) {
        return;
      }
      // Single large files get the same pre-flight as batches; the size is the
      // bytes actually written, not the on-disk file length, because the editor
      // buffer may be larger than what was last saved.
      final singleBudget = await ref
          .read(boardProvider)
          .ops
          .preflightUploadSpace(encodedBytes.length);
      if (singleBudget.status == SpaceBudgetStatus.insufficient) {
        ref
            .read(fileTransferProgressProvider.notifier)
            .fail(singleBudget.message);
        if (context.mounted) showIdeError(context, singleBudget.message);
        return;
      }

      try {
        ref
            .read(fileTransferProgressProvider.notifier)
            .start(
              direction: FileTransferDirection.upload,
              scope: FileTransferScope.file,
              totalFiles: 1,
              message: translateWithReplacements(
                ref,
                I18nKey.fileTransferPrepareUploadFile,
              ),
            );
        await ref
            .read(boardProvider)
            .ops
            .writeFileBytesWithProgress(
              targetPath,
              encodedBytes,
              currentFile: sourcePath,
              index: 1,
              totalFiles: 1,
            );
        ref
            .read(tabbedViewControllerProvider.notifier)
            .warnOpenFilesOverwritten(
              boardFiles: true,
              filePaths: [targetPath],
            );
        // The file is on the device now, so the board pane shows it immediately
        // instead of only after the reload below finishes its round trips.
        ref
            .read(boardFileItemsProvider.notifier)
            .notePathAdded(targetPath, isFolder: false);
        ref.read(boardFileItemsProvider.notifier).buildRootFileListItems();
        ref
            .read(fileTransferProgressProvider.notifier)
            .complete(
              message: translateWithReplacements(
                ref,
                I18nKey.fileMessageUploadedToDevice,
                {'path': displayPathName(targetPath)},
              ),
            );
      } catch (error) {
        ref
            .read(fileTransferProgressProvider.notifier)
            .fail(
              translateWithReplacements(ref, I18nKey.fileMessageUploadFailed, {
                'error': error.toString(),
              }),
            );
        rethrow;
      }

      if (context.mounted) {
        showEditorMessage(
          context,
          translateWithReplacements(ref, I18nKey.fileMessageUploadedToDevice, {
            'path': displayPathName(targetPath),
          }),
        );
      }
    } else if (selected?.data is FolderItem) {
      final targetPath = buildBoardUploadTargetPath(
        sourcePath: selected!.id,
        boardFolderPath: boardFolderTarget?.id,
      );
      if (isProjectPrivatePath(targetPath)) return;
      final progressNotifier = ref.read(fileTransferProgressProvider.notifier);
      final ignore = await _uploadIgnoreFilter();
      if (!context.mounted) return;
      final budget = await _preflightUpload(context, [
        selected.id,
      ], ignore: ignore);
      if (budget == null) return;
      try {
        await ref
            .read(boardProvider)
            .transfer
            .uploadFolder(
              selected.id,
              targetPath,
              cancel: progressNotifier.beginCancelToken(),
              ignore: ignore,
            );
        ref
            .read(tabbedViewControllerProvider.notifier)
            .warnOpenFilesOverwritten(
              boardFiles: true,
              folderPaths: [targetPath],
            );
        // A folder's children are listed on expand, so inserting the folder row
        // is all it takes for the upload to be visible right away.
        ref
            .read(boardFileItemsProvider.notifier)
            .notePathAdded(targetPath, isFolder: true);
        ref.read(boardFileItemsProvider.notifier).buildRootFileListItems();
        ref
            .read(fileTransferProgressProvider.notifier)
            .complete(
              message: translateWithReplacements(
                ref,
                I18nKey.fileMessageUploadedFolderToDevice,
                {'path': displayPathName(targetPath)},
              ),
            );
      } catch (error) {
        ref
            .read(fileTransferProgressProvider.notifier)
            .fail(
              translateWithReplacements(ref, I18nKey.fileMessageUploadFailed, {
                'error': error.toString(),
              }),
            );
        rethrow;
      }

      if (context.mounted) {
        showEditorMessage(
          context,
          translateWithReplacements(
            ref,
            I18nKey.fileMessageUploadedFolderToDevice,
            {'path': displayPathName(targetPath)},
          ),
        );
      }
    }
  }

  Future<void> uploadSelectedLocalFileItem(
    BuildContext context, {
    TabData? selectedTab,
  }) async {
    TreeNode<FileSystemItem>? selectedFolder;
    TreeNode<FileSystemItem>? selectedFile;
    if (selectedTab == null) {
      selectedFolder = getFocusFolderNode();
      selectedFile = getFocusFileNode();
    }

    final selected = selectedFile ?? selectedFolder;
    if (selected == null && selectedTab == null) {
      showEditorMessage(
        context,
        translateWithReplacements(ref, I18nKey.fileMessageSelectLocalItem),
      );
      return;
    }
    final selectedPath = selected?.id ?? selectedTab?.value.filePath;
    if (selectedPath != null && !isSafeLocalTransferPath(selectedPath)) {
      return;
    }
    if (selectedPath != null) {
      final boardFolderTarget = ref.read(boardProvider).getFocusFolderNode();
      final uploadTarget = buildBoardUploadTargetPath(
        sourcePath: selectedPath,
        boardFolderPath: boardFolderTarget?.id,
      );
      if (isProjectPrivatePath(uploadTarget)) return;
    }

    if (selected?.data is FileItem || selectedTab != null) {
      final String sourcePath = selected?.id ?? selectedTab!.value.filePath;
      String content;
      try {
        content = await localTextReader(sourcePath);
      } on FileSystemException {
        if (!context.mounted) return;
        await _uploadSelectedLocalItem(context, selectedTab: selectedTab);
        return;
      }
      // 检查 Local 文件在编辑器中显示的内容是否与实际内容一致
      if ((ref
                  .read(editorControllerMapProvider)[selected?.id ??
                      selectedTab?.value.filePath]
                  ?.text !=
              null) &&
          (content !=
              ref
                  .read(editorControllerMapProvider)[selected?.id ??
                      selectedTab?.value.filePath]!
                  .text)) {
        if (!context.mounted) return;
        showDialog(
          context: context,
          builder: (dialogContext) => AlertDialog(
            icon: const Icon(Icons.file_upload_outlined),
            title: const UseText(I18nKey.dialogLocalContentMismatchTitle),
            content: Text(
              translate(ref, I18nKey.dialogContentMismatchMessage).replaceAll(
                '{path}',
                displayPathName(
                  selected?.id ?? selectedTab?.value.filePath ?? '',
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const UseText(I18nKey.dialogCancelUpload),
              ),
              TextButton(
                onPressed: () async {
                  Navigator.pop(dialogContext, false);
                  // The dialog compared [sourcePath]'s buffer, so that is the
                  // tab that has to be saved. Waiting for the write is what
                  // makes the upload below read the new bytes.
                  if (!await ref
                      .read(fileProvider.notifier)
                      .saveTabForPath(sourcePath)) {
                    return;
                  }
                  if (!context.mounted) return;
                  await _uploadSelectedLocalItem(
                    context,
                    selectedTab: selectedTab,
                  );
                },
                child: const UseText(I18nKey.dialogEditorContent),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                  foregroundColor: Theme.of(context).colorScheme.onError,
                ),
                onPressed: () async {
                  ref.read(editorControllerMapProvider)[sourcePath]?.text =
                      content;
                  Navigator.pop(dialogContext, false);
                  if (!await ref
                      .read(fileProvider.notifier)
                      .saveTabForPath(sourcePath)) {
                    return;
                  }
                  if (!context.mounted) return;
                  await _uploadSelectedLocalItem(
                    context,
                    selectedTab: selectedTab,
                  );
                },
                child: const UseText(I18nKey.dialogActualContent),
              ),
            ],
          ),
        );
      } else {
        if (!context.mounted) return;
        _uploadSelectedLocalItem(context, selectedTab: selectedTab);
      }
    } else {
      if (!context.mounted) return;
      _uploadSelectedLocalItem(context, selectedTab: selectedTab);
    }
  }

  Future<void> _uploadLocalFileBytes(
    String sourcePath,
    String targetPath,
  ) async {
    if (!isSafeLocalTransferPath(sourcePath) ||
        isProjectPrivatePath(targetPath)) {
      return;
    }
    final bytes = await File(sourcePath).readAsBytes();
    final budget = await ref
        .read(boardProvider)
        .ops
        .preflightUploadSpace(bytes.length);
    if (budget.status == SpaceBudgetStatus.insufficient) {
      ref.read(fileTransferProgressProvider.notifier).fail(budget.message);
      throw InsufficientDeviceSpaceException(budget);
    }
    try {
      ref
          .read(fileTransferProgressProvider.notifier)
          .start(
            direction: FileTransferDirection.upload,
            scope: FileTransferScope.file,
            totalFiles: 1,
            message: translateWithReplacements(
              ref,
              I18nKey.fileTransferPrepareUploadFile,
            ),
          );
      await ref
          .read(boardProvider)
          .ops
          .writeFileBytesWithProgress(
            targetPath,
            bytes,
            currentFile: sourcePath,
            index: 1,
            totalFiles: 1,
          );
      ref
          .read(tabbedViewControllerProvider.notifier)
          .warnOpenFilesOverwritten(boardFiles: true, filePaths: [targetPath]);
      ref
          .read(boardFileItemsProvider.notifier)
          .notePathAdded(targetPath, isFolder: false);
      ref.read(boardFileItemsProvider.notifier).buildRootFileListItems();
      ref
          .read(fileTransferProgressProvider.notifier)
          .complete(
            message: translateWithReplacements(
              ref,
              I18nKey.fileMessageUploadedToDevice,
              {'path': displayPathName(targetPath)},
            ),
          );
    } catch (error) {
      ref
          .read(fileTransferProgressProvider.notifier)
          .fail(
            translateWithReplacements(ref, I18nKey.fileMessageUploadFailed, {
              'error': error.toString(),
            }),
          );
      rethrow;
    }
  }
}

final StateNotifierProvider<FileNotifier, Directory?> fileProvider =
    StateNotifierProvider(FileNotifier.new);
