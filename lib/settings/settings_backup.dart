/*
 * SPDX-FileCopyrightText: 2026 GitJournal contributors
 *
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

import 'dart:convert';

import 'package:dart_git/dart_git.dart';
import 'package:gitjournal/logger/logger.dart';
import 'package:gitjournal/repository_manager.dart';
import 'package:gitjournal/settings/git_config.dart';
import 'package:gitjournal/settings/repo_settings_file.dart';
import 'package:gitjournal/settings/storage_config.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// One repository inside a [SettingsBackup] document.
class BackupRepository {
  final String name;
  final String path;
  final bool storeInternally;
  final String? remoteUrl;
  final Map<String, dynamic> settings;

  /// SSH keys, passwords and git author info. Plain text – the backup file
  /// must be treated as sensitive.
  final Map<String, dynamic>? credentials;

  const BackupRepository({
    required this.name,
    required this.path,
    required this.storeInternally,
    required this.remoteUrl,
    required this.settings,
    this.credentials,
  });
}

class SettingsBackupDocument {
  /// Repositories contained in the backup.
  final List<BackupRepository> repositories;

  /// Settings of a legacy (v1) export that only contained the active repo.
  final Map<String, dynamic>? legacySettings;

  /// Path of the repository that was active when the backup was created.
  final String? activeRepositoryPath;

  const SettingsBackupDocument({
    required this.repositories,
    this.legacySettings,
    this.activeRepositoryPath,
  });

  bool get isLegacy => legacySettings != null;
}

/// Full backup of every repository and its settings.
///
/// Credentials (SSH keys, passwords and the git author) are included so the
/// backup can be restored – and the repository cloned – on another device.
/// The file is plain text, so it must be stored and shared securely. HTTPS
/// remotes have their user info (which may contain a token) stripped from the
/// URL before being written.
class SettingsBackup {
  static const version = 2;

  /// Preference keys (without the repo id prefix) that are treated as
  /// credentials and round-tripped through [applyCredentials].
  static const credentialKeys = {
    'sshPublicKey',
    'sshPrivateKey',
    'sshPassword',
    'sshKeyType',
    'gitAuthor',
    'gitAuthorEmail',
  };

  static Future<String> encode(RepositoryManager repoManager) async {
    final repositories = <Map<String, dynamic>>[];

    for (final id in repoManager.repoIds) {
      final storage = StorageConfig(id, repoManager.pref);
      storage.load();

      var path = '';
      try {
        path = p.normalize(
          await storage.buildRepoPath(repoManager.gitBaseDir),
        );
      } catch (ex, st) {
        Log.e('Failed to resolve repo path', ex: ex, stacktrace: st);
      }

      String? remoteUrl;
      if (path.isNotEmpty && GitRepository.isValidRepo(path)) {
        try {
          final repo = GitRepository.load(path);
          if (repo.config.remotes.isNotEmpty) {
            remoteUrl = _sanitizeRemoteUrl(repo.config.remotes.first.url);
          }
        } catch (ex, st) {
          Log.e('Failed to read git remote', ex: ex, stacktrace: st);
        }
      }

      final credentials = _credentials(repoManager.pref, id);

      repositories.add({
        'name': storage.folderName,
        'path': path,
        'storeInternally': storage.storeInternally,
        'remoteUrl': remoteUrl,
        'settings': RepoSettingsFile.snapshot(repoManager.pref, id),
        if (credentials.isNotEmpty) 'credentials': credentials,
      });
    }

    var activePath = '';
    final current = repoManager.currentRepo;
    if (current != null && current.repoPath.isNotEmpty) {
      activePath = p.normalize(current.repoPath);
    } else {
      final storage = StorageConfig(repoManager.currentId, repoManager.pref);
      storage.load();
      try {
        activePath = p.normalize(
          await storage.buildRepoPath(repoManager.gitBaseDir),
        );
      } catch (_) {
        // The repo may not be reachable anymore - leave it empty.
      }
    }

    final data = <String, dynamic>{
      'version': version,
      'app': 'GitJournal',
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
      'activeRepositoryPath': activePath.isEmpty ? null : activePath,
      'repositories': repositories,
    };
    return const JsonEncoder.withIndent('  ').convert(data);
  }

  /// Parses a v2 backup or a legacy v1 settings export.
  static SettingsBackupDocument? parse(String json) {
    try {
      // Files that went through other tools often start with a UTF-8 BOM,
      // which makes jsonDecode reject otherwise valid JSON.
      final text = json.startsWith('\uFEFF') ? json.substring(1) : json;
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) {
        Log.w(
          'Settings backup rejected: top-level JSON is ${decoded.runtimeType}',
        );
        return null;
      }
      if (decoded['app'] != null && decoded['app'] != 'GitJournal') {
        Log.w(
          'Settings backup rejected: unexpected app marker',
          props: {'app': decoded['app']?.toString()},
        );
        return null;
      }

      final rawRepos = decoded['repositories'];
      if (rawRepos is List) {
        final repos = <BackupRepository>[];
        for (var i = 0; i < rawRepos.length; i++) {
          final raw = rawRepos[i];
          if (raw is! Map<String, dynamic>) {
            Log.w(
              'Settings backup rejected: repository $i is ${raw.runtimeType}',
            );
            continue;
          }
          final settings = raw['settings'];
          if (settings is! Map<String, dynamic>) {
            Log.w(
              'Settings backup rejected: repository $i settings is ${settings.runtimeType}',
            );
            continue;
          }

          // The path points at the device the backup was exported on. It is
          // allowed to be empty (path resolution failed while exporting) or
          // to point at a folder that does not exist here - such repositories
          // are cloned from their remote URL on import.
          final rawPath = raw['path'];
          if (rawPath != null && rawPath is! String) {
            Log.w(
              'Settings backup rejected: repository $i path is ${rawPath.runtimeType}',
            );
            continue;
          }
          final path = rawPath as String? ?? '';

          final rawCredentials = raw['credentials'];
          Map<String, dynamic>? credentials;
          if (rawCredentials is Map) {
            credentials = Map<String, dynamic>.from(rawCredentials);
          }

          repos.add(
            BackupRepository(
              name: raw['name'] as String? ??
                  (path.isEmpty ? '' : p.basename(path)),
              path: path,
              storeInternally: raw['storeInternally'] == true,
              remoteUrl: raw['remoteUrl'] as String?,
              settings: settings,
              credentials: credentials,
            ),
          );
        }
        if (repos.isEmpty) {
          Log.w(
            'Settings backup rejected: no valid repositories',
            props: {'entries': rawRepos.length},
          );
          return null;
        }
        return SettingsBackupDocument(
          repositories: repos,
          activeRepositoryPath: decoded['activeRepositoryPath'] as String?,
        );
      }

      final settings = decoded['settings'];
      if (settings is Map<String, dynamic>) {
        return SettingsBackupDocument(
          repositories: const [],
          legacySettings: settings,
        );
      }
      Log.w(
        'Settings backup rejected: no repositories list or legacy settings object',
        props: {
          'topLevelKeys': decoded.keys.toList(),
          'repositoriesType': rawRepos.runtimeType.toString(),
          'settingsType': settings.runtimeType.toString(),
        },
      );
      return null;
    } catch (e) {
      // Do not log the exception message: JSON format errors can include a
      // snippet of the file, which may contain credentials.
      Log.w('Settings backup rejected: parser threw ${e.runtimeType}');
      return null;
    }
  }

  /// Reads the credential-related preferences of [id] into a plain map.
  static Map<String, dynamic> _credentials(SharedPreferences pref, String id) {
    final gitConfig = GitConfig(id, pref);
    gitConfig.load();

    final creds = <String, dynamic>{};
    void put(String key, String? value) {
      if (value != null && value.isNotEmpty) creds[key] = value;
    }

    put('sshPublicKey', gitConfig.sshPublicKey);
    put('sshPrivateKey', gitConfig.sshPrivateKey);
    put('sshPassword', gitConfig.sshPassword);
    put(
      'sshKeyType',
      SettingsSSHKey.fromEnum(gitConfig.sshKeyType).toInternalString(),
    );
    put('gitAuthor', gitConfig.gitAuthor);
    put('gitAuthorEmail', gitConfig.gitAuthorEmail);
    return creds;
  }

  /// Writes [credentials] into the preferences of [id].
  ///
  /// Only keys listed in [credentialKeys] are applied. When [overwrite] is
  /// `false` only missing values are added. Returns `true` when at least one
  /// value was applied.
  static Future<bool> applyCredentials(
    SharedPreferences pref,
    String id,
    Map<String, dynamic>? credentials, {
    required bool overwrite,
  }) async {
    if (credentials == null) return false;

    var applied = false;
    for (final name in credentialKeys) {
      final value = credentials[name];
      if (value is! String || value.isEmpty) continue;

      final key = '${id}_$name';
      if (!overwrite && pref.containsKey(key)) continue;

      await pref.setString(key, value);
      applied = true;
    }
    return applied;
  }

  static String? _sanitizeRemoteUrl(String url) {
    if (!url.startsWith('http://') && !url.startsWith('https://')) return url;
    try {
      final uri = Uri.parse(url);
      if (uri.userInfo.isEmpty) return url;
      return uri.replace(userInfo: '').toString();
    } catch (_) {
      return null;
    }
  }
}
