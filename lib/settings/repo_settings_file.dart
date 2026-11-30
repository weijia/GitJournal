/*
 * SPDX-FileCopyrightText: 2026 GitJournal contributors
 *
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

import 'dart:convert';

import 'package:gitjournal/logger/logger.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:universal_io/io.dart';

/// Keeps a copy of the per-repository settings inside the repository itself.
///
/// The copy lives in `<repo>/.gitjournal/settings.json`, so it survives an
/// uninstall/reinstall as long as the repository directory does (for example
/// when the repository is stored on an SD card). The file is added to the
/// local `.git/info/exclude`, which means it is never committed or pushed.
///
/// The same JSON document can be exported to and imported from an arbitrary
/// file via the settings screen.
///
/// Credentials (SSH keys, passwords, tokens) are never written to this file.
class RepoSettingsFile {
  static const dirName = '.gitjournal';
  static const fileName = 'settings.json';
  static const version = 1;

  /// Device specific path settings. They point at the old installation and
  /// must not be restored.
  static const _excludedKeys = {
    'storageLocation',
    'storeInternally',
    'remoteGitRepoPath',
  };

  static File file(String repoPath) =>
      File(p.join(repoPath, dirName, fileName));

  static bool _isSecret(String key) {
    final k = key.toLowerCase();
    return k.contains('ssh') ||
        k.contains('password') ||
        k.contains('token') ||
        k.contains('secret') ||
        k.contains('credential');
  }

  /// Returns all settings of [id] as a plain map.
  static Map<String, dynamic> snapshot(
    SharedPreferences pref,
    String id,
  ) {    final prefix = '${id}_';
    final values = <String, dynamic>{};
    for (final key in pref.getKeys()) {
      if (!key.startsWith(prefix)) continue;
      final name = key.substring(prefix.length);
      if (_excludedKeys.contains(name) || _isSecret(name)) continue;

      final value = pref.get(key);
      if (value is String ||
          value is bool ||
          value is int ||
          value is double ||
          value is List<String>) {
        values[name] = value;
      }
    }
    return values;
  }

  /// Returns the settings of [id] as a pretty printed JSON document.
  static String encode(SharedPreferences pref, String id) {
    final data = <String, dynamic>{
      'version': version,
      'app': 'GitJournal',
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
      'settings': snapshot(pref, id),
    };
    return const JsonEncoder.withIndent('  ').convert(data);
  }

  /// Extracts the settings object from a JSON document, or returns `null` if
  /// the document is not one of ours.
  static Map<String, dynamic>? settingsFromJson(String json) {
    try {
      final decoded = jsonDecode(json);
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['app'] != null && decoded['app'] != 'GitJournal') return null;
      final settings = decoded['settings'];
      if (settings is! Map<String, dynamic>) return null;
      return settings;
    } catch (_) {
      return null;
    }
  }

  /// Applies [settings] to the preferences of [id].
  ///
  /// When [overwrite] is `false` only missing values are added. Returns `true`
  /// when at least one value was applied.
  static Future<bool> applySettings(
    SharedPreferences pref,
    String id,
    Map<String, dynamic> settings, {
    required bool overwrite,
  }) async {
    var applied = false;
    for (final entry in settings.entries) {
      final name = entry.key;
      if (_excludedKeys.contains(name) || _isSecret(name)) continue;

      final key = '${id}_$name';
      if (!overwrite && pref.containsKey(key)) continue;

      final value = entry.value;
      if (value is String) {
        await pref.setString(key, value);
      } else if (value is bool) {
        await pref.setBool(key, value);
      } else if (value is int) {
        await pref.setInt(key, value);
      } else if (value is double) {
        await pref.setDouble(key, value);
      } else if (value is List) {
        await pref.setStringList(
          key,
          value.map((e) => e.toString()).toList(),
        );
      } else {
        continue;
      }
      applied = true;
    }
    return applied;
  }

  /// Writes the current settings of [id] to the repository at [repoPath].
  static Future<void> save(
    SharedPreferences pref,
    String repoPath,
    String id,
  ) async {
    final json = encode(pref, id);

    try {
      final f = file(repoPath);
      await f.parent.create(recursive: true);
      await f.writeAsString(json, flush: true);
      await _excludeFromGit(repoPath);
    } catch (ex, st) {
      Log.e('Failed to save repo settings', ex: ex, stacktrace: st);
    }
  }

  /// Applies the settings stored in the repository that are not present in
  /// [pref] yet. Returns `true` when at least one value was restored.
  static Future<bool> restore(
    SharedPreferences pref,
    String repoPath,
    String id,
  ) async {
    try {
      final f = file(repoPath);
      if (!await f.exists()) return false;

      final settings = settingsFromJson(await f.readAsString());
      if (settings == null) return false;

      return applySettings(pref, id, settings, overwrite: false);
    } catch (ex, st) {
      Log.e('Failed to restore repo settings', ex: ex, stacktrace: st);
      return false;
    }
  }

  /// Makes sure the settings file is ignored by git. `.git/info/exclude` is
  /// local to the clone, so this does not modify the user's `.gitignore`.
  static Future<void> _excludeFromGit(String repoPath) async {
    final gitDir = Directory(p.join(repoPath, '.git'));
    if (!await gitDir.exists()) return;

    final exclude = File(p.join(gitDir.path, 'info', 'exclude'));
    var content = '';
    if (await exclude.exists()) {
      content = await exclude.readAsString();
    }

    final lines = content.split('\n').map((l) => l.trim()).toSet();
    if (lines.contains('$dirName/')) return;

    if (content.isNotEmpty && !content.endsWith('\n')) content += '\n';
    await exclude.parent.create(recursive: true);
    await exclude.writeAsString('$content$dirName/\n', flush: true);
  }
}
