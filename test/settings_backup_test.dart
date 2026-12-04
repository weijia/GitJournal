/*
 * SPDX-FileCopyrightText: 2026 GitJournal contributors
 *
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

import 'package:flutter_test/flutter_test.dart';
import 'package:gitjournal/settings/settings_backup.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('parse', () {
    test('parses a v2 backup', () {
      final doc = SettingsBackup.parse('''
{
  "version": 2,
  "app": "GitJournal",
  "activeRepositoryPath": "/storage/notes",
  "repositories": [
    {
      "name": "notes",
      "path": "/storage/notes",
      "storeInternally": false,
      "remoteUrl": "https://github.com/user/repo.git",
      "settings": {"theme": "dark"}
    }
  ]
}
''');

      expect(doc, isNotNull);
      expect(doc!.repositories, hasLength(1));
      expect(doc.repositories.single.name, 'notes');
      expect(doc.repositories.single.path, '/storage/notes');
      expect(doc.repositories.single.storeInternally, isFalse);
      expect(
        doc.repositories.single.remoteUrl,
        'https://github.com/user/repo.git',
      );
      expect(doc.repositories.single.settings, {'theme': 'dark'});
      expect(doc.activeRepositoryPath, '/storage/notes');
      expect(doc.isLegacy, isFalse);
    });

    test('parses a legacy v1 export', () {
      final doc = SettingsBackup.parse(
        '{"app":"GitJournal","settings":{"theme":"light"}}',
      );

      expect(doc, isNotNull);
      expect(doc!.isLegacy, isTrue);
      expect(doc.repositories, isEmpty);
      expect(doc.legacySettings, {'theme': 'light'});
      expect(doc.activeRepositoryPath, isNull);
    });

    test('rejects invalid, foreign and empty documents', () {
      expect(SettingsBackup.parse('not json'), isNull);
      expect(SettingsBackup.parse('{"app":"Other","settings":{}}'), isNull);
      expect(
        SettingsBackup.parse('{"app":"GitJournal","repositories":[]}'),
        isNull,
      );
      expect(
        SettingsBackup.parse(
          '{"app":"GitJournal","repositories":[{"path":"/a","settings":"x"}]}',
        ),
        isNull,
      );
    });

    test('parses a repository without a local path', () {
      // Paths belong to the device the backup was exported on, so they may be
      // empty when that device could not resolve them.
      final doc = SettingsBackup.parse('''
{
  "version": 2,
  "app": "GitJournal",
  "repositories": [
    {
      "name": "notes",
      "path": "",
      "remoteUrl": "git@github.com:user/repo.git",
      "settings": {}
    }
  ]
}
''');

      expect(doc, isNotNull);
      expect(doc!.repositories.single.path, isEmpty);
      expect(doc.repositories.single.remoteUrl, 'git@github.com:user/repo.git');
    });

    test('parses a repository whose path is missing', () {
      final doc = SettingsBackup.parse(
        '{"app":"GitJournal","repositories":[{"name":"notes","settings":{}}]}',
      );

      expect(doc, isNotNull);
      expect(doc!.repositories.single.path, isEmpty);
      expect(doc.repositories.single.name, 'notes');
    });

    test('accepts a file that starts with a UTF-8 BOM', () {
      final doc = SettingsBackup.parse(
        '\uFEFF{"app":"GitJournal","settings":{"theme":"dark"}}',
      );

      expect(doc, isNotNull);
      expect(doc!.legacySettings, {'theme': 'dark'});
    });

    test('parses credentials from a v2 backup', () {
      final doc = SettingsBackup.parse('''
{
  "version": 2,
  "app": "GitJournal",
  "repositories": [
    {
      "name": "notes",
      "path": "/storage/notes",
      "remoteUrl": "git@github.com:user/repo.git",
      "settings": {},
      "credentials": {
        "sshPrivateKey": "PRIVATE",
        "sshPassword": "pwd",
        "sshKeyType": "Ed25519"
      }
    }
  ]
}
''');

      expect(doc, isNotNull);
      expect(doc!.repositories.single.credentials, {
        'sshPrivateKey': 'PRIVATE',
        'sshPassword': 'pwd',
        'sshKeyType': 'Ed25519',
      });
    });

    test('leaves credentials null when absent', () {
      final doc = SettingsBackup.parse('''
{
  "version": 2,
  "app": "GitJournal",
  "repositories": [
    {"name": "notes", "path": "/storage/notes", "settings": {}}
  ]
}
''');

      expect(doc, isNotNull);
      expect(doc!.repositories.single.credentials, isNull);
    });
  });

  group('applyCredentials', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('writes credential prefs for the repo id and ignores unknown keys',
        () async {
      final pref = await SharedPreferences.getInstance();
      final applied = await SettingsBackup.applyCredentials(
        pref,
        '3',
        const {
          'sshPublicKey': 'PUBLIC',
          'sshPrivateKey': 'PRIVATE',
          'sshPassword': 'hunter2',
          'sshKeyType': 'Ed25519',
          'gitAuthor': 'Ada',
          'gitAuthorEmail': 'ada@example.com',
          'ignored': 'nope',
        },
        overwrite: true,
      );

      expect(applied, isTrue);
      expect(pref.getString('3_sshPublicKey'), 'PUBLIC');
      expect(pref.getString('3_sshPrivateKey'), 'PRIVATE');
      expect(pref.getString('3_sshPassword'), 'hunter2');
      expect(pref.getString('3_sshKeyType'), 'Ed25519');
      expect(pref.getString('3_gitAuthor'), 'Ada');
      expect(pref.getString('3_gitAuthorEmail'), 'ada@example.com');
      expect(pref.containsKey('3_ignored'), isFalse);
    });

    test('merge mode does not overwrite existing values', () async {
      final pref = await SharedPreferences.getInstance();
      await pref.setString('1_sshPrivateKey', 'EXISTING');

      final applied = await SettingsBackup.applyCredentials(
        pref,
        '1',
        const {'sshPrivateKey': 'NEW', 'sshPassword': 'pwd'},
        overwrite: false,
      );

      expect(applied, isTrue);
      expect(pref.getString('1_sshPrivateKey'), 'EXISTING');
      expect(pref.getString('1_sshPassword'), 'pwd');
    });

    test('returns false when nothing is applied', () async {
      final pref = await SharedPreferences.getInstance();

      expect(
        await SettingsBackup.applyCredentials(pref, '1', null, overwrite: true),
        isFalse,
      );
      expect(
        await SettingsBackup.applyCredentials(
          pref,
          '1',
          const {'sshPrivateKey': ''},
          overwrite: true,
        ),
        isFalse,
      );
    });
  });
}
