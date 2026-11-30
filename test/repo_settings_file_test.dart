/*
 * SPDX-FileCopyrightText: 2026 GitJournal contributors
 *
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitjournal/settings/repo_settings_file.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> main() async {
  TestWidgetsFlutterBinding.ensureInitialized();

  const id = '0';
  late SharedPreferences pref;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      '${id}_theme': 'dark',
      '${id}_syncFrequency': 'daily',
      '${id}_saveTitleInH1': false,
      '${id}_inlineTagPrefixes': <String>['#', '@'],
      '${id}_sshPrivateKey': 'PRIVATE',
      '${id}_sshPassword': 'secret-pass',
      '${id}_storageLocation': '/old/sdcard',
      '${id}_storeInternally': false,
      '${id}_remoteGitRepoPath': 'old-folder',
      'activeRepo': '0',
    });
    pref = await SharedPreferences.getInstance();
  });

  group('encode', () {
    test('exports settings without secrets or device paths', () {
      final json = RepoSettingsFile.encode(pref, id);
      final decoded = jsonDecode(json) as Map<String, dynamic>;
      final settings = decoded['settings'] as Map<String, dynamic>;

      expect(decoded['app'], 'GitJournal');
      expect(decoded['version'], RepoSettingsFile.version);
      expect(settings['theme'], 'dark');
      expect(settings['syncFrequency'], 'daily');
      expect(settings['saveTitleInH1'], false);
      expect(settings['inlineTagPrefixes'], ['#', '@']);

      expect(settings.containsKey('sshPrivateKey'), isFalse);
      expect(settings.containsKey('sshPassword'), isFalse);
      expect(settings.containsKey('storageLocation'), isFalse);
      expect(settings.containsKey('storeInternally'), isFalse);
      expect(settings.containsKey('remoteGitRepoPath'), isFalse);
    });

    test('does not export settings of other repositories', () {
      final settings = RepoSettingsFile.settingsFromJson(
        RepoSettingsFile.encode(pref, '1'),
      );
      expect(settings, isNotNull);
      expect(settings, isEmpty);
    });
  });

  group('settingsFromJson', () {
    test('returns null for invalid json', () {
      expect(RepoSettingsFile.settingsFromJson('not json'), isNull);
    });

    test('returns null for a foreign document', () {
      expect(
        RepoSettingsFile.settingsFromJson('{"app":"Other","settings":{}}'),
        isNull,
      );
      expect(RepoSettingsFile.settingsFromJson('{"foo":1}'), isNull);
    });

    test('reads a valid document', () {
      final settings = RepoSettingsFile.settingsFromJson(
        '{"app":"GitJournal","settings":{"theme":"light"}}',
      );
      expect(settings, {'theme': 'light'});
    });
  });

  group('applySettings', () {
    test('merge only fills missing values', () async {
      final applied = await RepoSettingsFile.applySettings(
        pref,
        id,
        {
          'theme': 'light',
          'newSetting': 'x',
          'storageLocation': '/new/sdcard',
        },
        overwrite: false,
      );

      expect(applied, isTrue);
      expect(pref.getString('${id}_theme'), 'dark');
      expect(pref.getString('${id}_newSetting'), 'x');
      expect(pref.getString('${id}_storageLocation'), '/old/sdcard');
    });

    test('overwrite replaces existing values but skips secrets', () async {
      final applied = await RepoSettingsFile.applySettings(
        pref,
        id,
        {
          'theme': 'light',
          'sshPrivateKey': 'LEAK',
          'token': 'LEAK',
        },
        overwrite: true,
      );

      expect(applied, isTrue);
      expect(pref.getString('${id}_theme'), 'light');
      expect(pref.getString('${id}_sshPrivateKey'), 'PRIVATE');
      expect(pref.containsKey('${id}_token'), isFalse);
    });

    test('returns false when nothing can be applied', () async {
      final applied = await RepoSettingsFile.applySettings(
        pref,
        id,
        {'sshPrivateKey': 'LEAK'},
        overwrite: true,
      );

      expect(applied, isFalse);
    });

    test('applies values to another repository id', () async {
      await RepoSettingsFile.applySettings(
        pref,
        '2',
        {'theme': 'light'},
        overwrite: false,
      );

      expect(pref.getString('2_theme'), 'light');
      expect(pref.getString('${id}_theme'), 'dark');
    });
  });
}
