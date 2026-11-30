/*
 * SPDX-FileCopyrightText: 2026 GitJournal contributors
 *
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

import 'dart:convert';

import 'package:dart_git/dart_git.dart';
import 'package:gitjournal/logger/logger.dart';
import 'package:gitjournal/repository_manager.dart';
import 'package:gitjournal/settings/repo_settings_file.dart';
import 'package:gitjournal/settings/storage_config.dart';
import 'package:path/path.dart' as p;

/// One repository inside a [SettingsBackup] document.
class BackupRepository {
  final String name;
  final String path;
  final bool storeInternally;
  final String? remoteUrl;
  final Map<String, dynamic> settings;

  const BackupRepository({
    required this.name,
    required this.path,
    required this.storeInternally,
    required this.remoteUrl,
    required this.settings,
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
/// Credentials are never included. HTTPS remotes have their user info (which
/// may contain a token) stripped before being written.
class SettingsBackup {
  static const version = 2;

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

      repositories.add({
        'name': storage.folderName,
        'path': path,
        'storeInternally': storage.storeInternally,
        'remoteUrl': remoteUrl,
        'settings': RepoSettingsFile.snapshot(repoManager.pref, id),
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
      final decoded = jsonDecode(json);
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['app'] != null && decoded['app'] != 'GitJournal') return null;

      final rawRepos = decoded['repositories'];
      if (rawRepos is List) {
        final repos = <BackupRepository>[];
        for (final raw in rawRepos) {
          if (raw is! Map<String, dynamic>) continue;
          final settings = raw['settings'];
          if (settings is! Map<String, dynamic>) continue;
          final path = raw['path'];
          if (path is! String || path.isEmpty) continue;

          repos.add(
            BackupRepository(
              name: raw['name'] as String? ?? p.basename(path),
              path: path,
              storeInternally: raw['storeInternally'] == true,
              remoteUrl: raw['remoteUrl'] as String?,
              settings: settings,
            ),
          );
        }
        if (repos.isEmpty) return null;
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
      return null;
    } catch (_) {
      return null;
    }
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
