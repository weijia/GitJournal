/*
 * SPDX-FileCopyrightText: 2019-2021 Vishesh Handa <me@vhanda.in>
 *
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

import 'dart:convert';
import 'dart:typed_data';

import 'package:dart_git/dart_git.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:gitjournal/l10n.dart';
import 'package:gitjournal/logger/logger.dart';
import 'package:gitjournal/repository_manager.dart';
import 'package:gitjournal/screens/home_screen.dart';
import 'package:gitjournal/setup/clone.dart';
import 'package:gitjournal/settings/repo_settings_file.dart';
import 'package:gitjournal/settings/settings_backup.dart';
import 'package:gitjournal/widgets/home_widget_service.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';
import 'package:universal_io/io.dart' show Directory, File, Platform;

class SettingsReposScreen extends StatefulWidget {
  static const routePath = '/settings/repos';

  const SettingsReposScreen({super.key});

  @override
  State<SettingsReposScreen> createState() => _SettingsReposScreenState();
}

class _SettingsReposScreenState extends State<SettingsReposScreen> {
  @override
  Widget build(BuildContext context) {
    var repoManager = context.watch<RepositoryManager>();

    return Scaffold(
      appBar: AppBar(
        title: Text(context.loc.settingsReposTitle),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () {
            Navigator.of(context).pop();
          },
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.folder_open),
            tooltip: 'Open existing repository',
            onPressed: () => _openExistingRepo(),
          ),
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: context.loc.settingsReposAddRepo,
            onPressed: () => _addRepo(context),
          ),
          PopupMenuButton<String>(
            onSelected: (value) {
              if (value == 'export') {
                _exportSettings();
              } else if (value == 'import') {
                _importSettings();
              }
            },
            itemBuilder: (context) => [
              const PopupMenuItem(
                value: 'export',
                child: Row(
                  children: [
                    Icon(Icons.upload_file, size: 20),
                    SizedBox(width: 8),
                    Text('Export backup'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'import',
                child: Row(
                  children: [
                    Icon(Icons.download, size: 20),
                    SizedBox(width: 8),
                    Text('Import backup'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      body: ListView.separated(
        padding: const EdgeInsets.symmetric(vertical: 8.0),
        itemCount: repoManager.repoIds.length,
        separatorBuilder: (context, index) => const Divider(height: 1),
        itemBuilder: (context, index) {
          var repoId = repoManager.repoIds[index];
          return _RepoListTile(
            repoId: repoId,
            isCurrent: repoManager.currentId == repoId,
            onTap: () => _switchToRepo(context, repoId),
            onRename: () => _renameRepo(context, repoId),
            onDelete: () => _deleteRepo(context, repoId),
            onAddToHome: () => _addToHomeScreen(context, repoId),
          );
        },
      ),
    );
  }

  Future<void> _openExistingRepo() async {
    if (Platform.isAndroid) {
      // Best effort - older Android versions need this to read the SD card.
      await Permission.storage.request();
    }

    var dir = await FilePicker.platform.getDirectoryPath();
    if (dir == null || dir.isEmpty) return;
    if (!mounted) return;

    dir = p.normalize(dir);
    if (!GitRepository.isValidRepo(dir)) {
      Log.e("Selected directory is not a git repo: $dir");
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('The selected folder is not a Git repository'),
        ),
      );
      return;
    }

    try {
      var repoManager = context.read<RepositoryManager>();
      await repoManager.openExistingRepo(
        storageLocation: p.dirname(dir),
        folderName: p.basename(dir),
      );
      if (!mounted) return;
      Navigator.of(context).pushNamedAndRemoveUntil(
        HomeScreen.routePath,
        (r) => r.isFirst,
      );
    } catch (e) {
      Log.e("Failed to open existing repo", ex: e);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Failed to open the selected repository'),
          ),
        );
      }
    }
  }

  Future<void> _exportSettings() async {
    final repoManager = context.read<RepositoryManager>();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Export backup'),
        content: const Text(
          'This backup includes your SSH keys and passwords in plain text. '
          'Only save or share it somewhere secure.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(
              MaterialLocalizations.of(context).cancelButtonLabel,
            ),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Export'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!mounted) return;

    try {
      final json = await SettingsBackup.encode(repoManager);
      final path = await FilePicker.platform.saveFile(
        dialogTitle: 'Export GitJournal backup',
        fileName: 'gitjournal-backup.json',
        type: FileType.custom,
        allowedExtensions: ['json'],
        bytes: Uint8List.fromList(utf8.encode(json)),
      );
      if (path == null) return;

      // file_picker writes the bytes itself on mobile, on desktop it only
      // returns the chosen path.
      if (!Platform.isAndroid && !Platform.isIOS) {
        await File(path).writeAsString(json, flush: true);
      }

      if (!mounted) return;
      _showSnackBar('Backup exported');
    } catch (e) {
      Log.e('Failed to export settings', ex: e);
      if (mounted) _showSnackBar('Failed to export settings');
    }
  }

  Future<void> _importSettings() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: 'Import GitJournal backup',
      type: FileType.custom,
      allowedExtensions: ['json'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;
    if (!mounted) return;

    final picked = result.files.single;
    Log.i(
      'Import backup: selected file',
      props: {
        'name': picked.name,
        'size': picked.size,
        'hasBytes': picked.bytes != null,
        'hasPath': picked.path != null,
      },
    );
    String? json;
    try {
      if (picked.bytes != null) {
        json = utf8.decode(picked.bytes!);
      } else if (picked.path != null) {
        json = await File(picked.path!).readAsString();
      }
    } catch (e) {
      Log.e('Failed to read settings file', ex: e);
      if (mounted) _showSnackBar('Failed to read the selected file');
      return;
    }
    if (json == null) {
      Log.w('Import backup: picker returned neither bytes nor a file path');
      if (mounted) _showSnackBar('Failed to read the selected file');
      return;
    }
    Log.i('Import backup: read ${json.length} characters');
    if (!mounted) return;

    final backup = SettingsBackup.parse(json);
    if (backup == null) {
      Log.w('Import backup: selected file was rejected by the parser');
      _showSnackBar('The selected file is not a GitJournal settings export');
      return;
    }
    Log.i(
      'Import backup: parsed ${backup.repositories.length} repositories '
      '(legacy: ${backup.isLegacy})',
    );

    final dialogText = backup.isLegacy
        ? '${backup.legacySettings!.length} settings found.\n\n'
            'Merge only adds values that are missing. '
            'Overwrite replaces the values present in the file.'
        : '${backup.repositories.length} repositor${backup.repositories.length == 1 ? 'y' : 'ies'} found.\n\n'
            'Repositories whose folder still exists will be mounted; others '
            'will be cloned from their remote URL using the credentials in '
            'the backup. Merge only adds missing settings, Overwrite replaces '
            'them.';

    final overwrite = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Import backup'),
        content: Text(dialogText),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              MaterialLocalizations.of(context).cancelButtonLabel,
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Merge'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Overwrite'),
          ),
        ],
      ),
    );
    if (overwrite == null) return;
    if (!mounted) return;

    final repoManager = context.read<RepositoryManager>();
    var applied = false;
    var restoredRepos = 0;
    var clonedRepos = 0;
    var skippedRepos = 0;
    var failedRepos = 0;
    final failedNames = <String>[];

    final mountedPaths = <String, String>{};
    final current = repoManager.currentRepo;
    if (current != null && current.repoPath.isNotEmpty) {
      mountedPaths[p.normalize(current.repoPath)] = repoManager.currentId;
    }

    // Track which backup entry maps to which repo id so the active repository
    // can be restored even after it was cloned to a new local path.
    final resultIds = List<String?>.filled(backup.repositories.length, null);

    final activePath = backup.activeRepositoryPath;
    int? activeIndex;
    if (activePath != null) {
      final normActive = p.normalize(activePath);
      for (var i = 0; i < backup.repositories.length; i++) {
        if (p.normalize(backup.repositories[i].path) == normActive) {
          activeIndex = i;
          break;
        }
      }
    }

    if (backup.legacySettings != null) {
      applied = await RepoSettingsFile.applySettings(
        repoManager.pref,
        repoManager.currentId,
        backup.legacySettings!,
        overwrite: overwrite,
      );
    }

    for (var i = 0; i < backup.repositories.length; i++) {
      final entry = backup.repositories[i];
      final path = entry.path.isEmpty ? '' : p.normalize(entry.path);
      var id = path.isEmpty ? null : mountedPaths[path];

      // 1. The folder already exists on this device → mount it.
      if (id == null && path.isNotEmpty) {
        final exists = await Directory(path).exists();
        if (exists && GitRepository.isValidRepo(path)) {
          id = await repoManager.openExistingRepo(
            storageLocation: p.dirname(path),
            folderName: p.basename(path),
            syncOnBoot: false,
          );
          mountedPaths[path] = id;
          restoredRepos++;
        }
      }

      // 2. No local folder → clone from the backup's remote URL using the
      //    imported credentials.
      if (id == null) {
        final remoteUrl = entry.remoteUrl;
        if (remoteUrl == null || remoteUrl.isEmpty) {
          skippedRepos++;
          continue;
        }

        final creds = entry.credentials ?? const <String, dynamic>{};
        final preferredName = entry.name.isNotEmpty
            ? entry.name
            : folderNameFromCloneUrl(remoteUrl);
        final clonedId = await _cloneRepoWithProgress(
          repoManager: repoManager,
          folderName: preferredName,
          remoteUrl: remoteUrl,
          credentials: creds,
        );
        if (clonedId == null) {
          failedRepos++;
          failedNames.add(entry.name.isNotEmpty ? entry.name : remoteUrl);
          continue;
        }
        id = clonedId;
        clonedRepos++;
      }

      resultIds[i] = id;

      final entryApplied = await RepoSettingsFile.applySettings(
        repoManager.pref,
        id,
        entry.settings,
        overwrite: overwrite,
      );
      final credApplied = await SettingsBackup.applyCredentials(
        repoManager.pref,
        id,
        entry.credentials,
        overwrite: overwrite,
      );
      applied = applied || entryApplied || credApplied;
    }
    if (!mounted) return;

    final activeId = activeIndex != null ? resultIds[activeIndex] : null;
    if (activeId != null && activeId != repoManager.currentId) {
      await repoManager.setCurrentRepo(activeId);
    } else {
      await repoManager.buildActiveRepository(syncOnBoot: false);
    }
    if (!mounted) return;

    final totalRestored = restoredRepos + clonedRepos;
    if (totalRestored == 0) {
      if (applied) {
        _showSnackBar('Settings imported');
      } else if (failedRepos > 0) {
        _showSnackBar('Failed to restore: ${failedNames.join(', ')}');
      } else if (skippedRepos > 0) {
        _showSnackBar(
          'No repository could be restored: folder not found and no remote '
          'URL to clone from',
        );
      } else {
        _showSnackBar('Nothing to import');
      }
    } else {
      final parts = <String>[
        if (restoredRepos > 0) 'restored $restoredRepos',
        if (clonedRepos > 0) 'cloned $clonedRepos',
      ];
      final plural = totalRestored == 1 ? 'y' : 'ies';
      var message = '${parts.join(', ')} repositor$plural';
      if (skippedRepos > 0) message += ', skipped $skippedRepos';
      if (failedRepos > 0) message += ', failed $failedRepos';
      _showSnackBar(message);
    }
  }

  Future<String?> _cloneRepoWithProgress({
    required RepositoryManager repoManager,
    required String folderName,
    required String remoteUrl,
    required Map<String, dynamic> credentials,
  }) async {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        content: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 16),
            Expanded(child: Text('Cloning $remoteUrl…')),
          ],
        ),
      ),
    );

    try {
      return await repoManager.cloneRepo(
        folderName: folderName,
        remoteUrl: remoteUrl,
        sshPublicKey: credentials['sshPublicKey'] as String? ?? '',
        sshPrivateKey: credentials['sshPrivateKey'] as String? ?? '',
        sshPassword: credentials['sshPassword'] as String? ?? '',
        authorName: credentials['gitAuthor'] as String? ?? 'GitJournal',
        authorEmail:
            credentials['gitAuthorEmail'] as String? ?? 'app@gitjournal.io',
        onProgress: (_) {},
      );
    } catch (e, st) {
      Log.e('Failed to clone repository during import',
          ex: e, stacktrace: st);
      return null;
    } finally {
      if (mounted) Navigator.of(context).pop();
    }
  }

  void _showSnackBar(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _addRepo(BuildContext context) async {
    var nameController = TextEditingController();
    var formKey = GlobalKey<FormState>();

    var result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.loc.settingsReposAddRepo),
        content: Form(
          key: formKey,
          child: TextFormField(
            controller: nameController,
            autofocus: true,
            decoration: InputDecoration(
              labelText: context.loc.settingsReposRepoName,
              hintText: context.loc.settingsReposRepoNameHint,
            ),
            validator: (value) {
              if (value == null || value.trim().isEmpty) {
                return context.loc.settingsReposRepoNameError;
              }
              return null;
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          TextButton(
            onPressed: () {
              if (formKey.currentState?.validate() ?? false) {
                Navigator.pop(context, true);
              }
            },
            child: Text(MaterialLocalizations.of(context).okButtonLabel),
          ),
        ],
      ),
    );

    if (result == true) {
      var name = nameController.text.trim();
      try {
        var repoManager = context.read<RepositoryManager>();
        var newId = await repoManager.addRepoAndSwitch();
        if (name.isNotEmpty && name != 'repo_$newId') {
          await repoManager.renameRepo(newId, name);
        }
        if (mounted) {
          Navigator.of(context).pushNamedAndRemoveUntil(
            HomeScreen.routePath,
            (r) => r.isFirst,
          );
        }
      } catch (e) {
        Log.e("Failed to add repo", ex: e);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(context.loc.settingsReposAddError)),
          );
        }
      }
    }
  }

  Future<void> _switchToRepo(BuildContext context, String repoId) async {
    var repoManager = context.read<RepositoryManager>();
    if (repoManager.currentId == repoId) return;

    try {
      await repoManager.setCurrentRepo(repoId);
      if (mounted) {
        Navigator.of(context).pushNamedAndRemoveUntil(
          HomeScreen.routePath,
          (r) => r.isFirst,
        );
      }
    } catch (e) {
      Log.e("Failed to switch repo", ex: e);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.loc.settingsReposSwitchError)),
        );
      }
    }
  }

  Future<void> _renameRepo(BuildContext context, String repoId) async {
    var repoManager = context.read<RepositoryManager>();
    var currentName = repoManager.repoFolderName(repoId);
    var nameController = TextEditingController(text: currentName);
    var formKey = GlobalKey<FormState>();

    var result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.loc.settingsReposRenameRepo),
        content: Form(
          key: formKey,
          child: TextFormField(
            controller: nameController,
            autofocus: true,
            decoration: InputDecoration(
              labelText: context.loc.settingsReposRepoName,
            ),
            validator: (value) {
              if (value == null || value.trim().isEmpty) {
                return context.loc.settingsReposRepoNameError;
              }
              return null;
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          TextButton(
            onPressed: () {
              if (formKey.currentState?.validate() ?? false) {
                Navigator.pop(context, true);
              }
            },
            child: Text(MaterialLocalizations.of(context).saveButtonLabel),
          ),
        ],
      ),
    );

    if (result == true) {
      var newName = nameController.text.trim();
      try {
        await repoManager.renameRepo(repoId, newName);
      } catch (e) {
        Log.e("Failed to rename repo", ex: e);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(context.loc.settingsReposRenameError)),
          );
        }
      }
    }
  }

  Future<void> _deleteRepo(BuildContext context, String repoId) async {
    var repoManager = context.read<RepositoryManager>();
    var repoName = repoManager.repoFolderName(repoId);
    var isCurrent = repoManager.currentId == repoId;

    var confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.loc.settingsReposDeleteRepo),
        content: Text(
          isCurrent
              ? context.loc.settingsReposDeleteCurrentWarning(repoName)
              : context.loc.settingsReposDeleteWarning(repoName),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.loc.settingsReposDelete),
          ),
        ],
      ),
    );

    if (confirm == true) {
      try {
        await repoManager.deleteRepo(repoId);
        if (mounted && isCurrent) {
          Navigator.of(context).pushNamedAndRemoveUntil(
            HomeScreen.routePath,
            (r) => r.isFirst,
          );
        }
      } catch (e) {
        Log.e("Failed to delete repo", ex: e);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(context.loc.settingsReposDeleteError)),
          );
        }
      }
    }
  }

  Future<void> _addToHomeScreen(BuildContext context, String repoId) async {
    var repoManager = context.read<RepositoryManager>();
    var repoName = repoManager.repoFolderName(repoId);

    try {
      final success = await HomeWidgetService.requestPinRepoWidget(
        repoId: repoId,
        repoName: repoName,
      );

      if (success && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.loc.settingsReposWidgetAdded(repoName)),
          ),
        );
      } else if (!success && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.loc.settingsReposWidgetPinFailed),
          ),
        );
      }
    } catch (e) {
      Log.e("Failed to add widget to home screen", ex: e);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.loc.settingsReposWidgetError),
          ),
        );
      }
    }
  }
}

class _RepoListTile extends StatelessWidget {
  final String repoId;
  final bool isCurrent;
  final VoidCallback onTap;
  final VoidCallback onRename;
  final VoidCallback onDelete;
  final VoidCallback onAddToHome;

  const _RepoListTile({
    required this.repoId,
    required this.isCurrent,
    required this.onTap,
    required this.onRename,
    required this.onDelete,
    required this.onAddToHome,
  });

  @override
  Widget build(BuildContext context) {
    var repoManager = context.watch<RepositoryManager>();
    var repoName = repoManager.repoFolderName(repoId);
    var theme = Theme.of(context);

    return ListTile(
      leading: FaIcon(
        FontAwesomeIcons.book,
        color: isCurrent ? theme.colorScheme.secondary : null,
      ),
      title: Text(
        repoName,
        style: TextStyle(
          fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
          color: isCurrent ? theme.colorScheme.secondary : null,
        ),
      ),
      subtitle: isCurrent
          ? Text(context.loc.settingsReposCurrentBadge)
          : null,
      trailing: PopupMenuButton<String>(
        onSelected: (value) {
          switch (value) {
            case 'rename':
              onRename();
              break;
            case 'delete':
              onDelete();
              break;
            case 'add_to_home':
              onAddToHome();
              break;
          }
        },
        itemBuilder: (context) => [
          PopupMenuItem(
            value: 'add_to_home',
            child: Row(
              children: [
                const Icon(Icons.home, size: 20),
                const SizedBox(width: 8),
                Text(context.loc.settingsReposAddToHome),
              ],
            ),
          ),
          PopupMenuItem(
            value: 'rename',
            child: Row(
              children: [
                const Icon(Icons.edit, size: 20),
                const SizedBox(width: 8),
                Text(context.loc.settingsReposRenameRepo),
              ],
            ),
          ),
          PopupMenuItem(
            value: 'delete',
            enabled: repoManager.repoIds.length > 1,
            child: Row(
              children: [
                Icon(Icons.delete,
                    size: 20,
                    color: repoManager.repoIds.length > 1
                        ? theme.colorScheme.error
                        : theme.disabledColor),
                const SizedBox(width: 8),
                Text(
                  context.loc.settingsReposDeleteRepo,
                  style: TextStyle(
                    color: repoManager.repoIds.length > 1
                        ? theme.colorScheme.error
                        : theme.disabledColor,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      onTap: onTap,
    );
  }
}
