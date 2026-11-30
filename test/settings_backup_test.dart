/*
 * SPDX-FileCopyrightText: 2026 GitJournal contributors
 *
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

import 'package:flutter_test/flutter_test.dart';
import 'package:gitjournal/settings/settings_backup.dart';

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
          '{"app":"GitJournal","repositories":[{"settings":{}}]}',
        ),
        isNull,
      );
    });
  });
}
