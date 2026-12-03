/*
 * SPDX-FileCopyrightText: 2019-2021 Vishesh Handa <me@vhanda.in>
 *
 * SPDX-License-Identifier: AGPL-3.0-or-later
 */

import 'package:dart_git/dart_git.dart';
import 'package:flutter/material.dart';
import 'package:git_setup/git_transfer_progress.dart';
import 'package:gitjournal/logger/logger.dart';
import 'package:gitjournal/repository.dart';
import 'package:gitjournal/settings/settings.dart';
import 'package:gitjournal/settings/storage_config.dart';
import 'package:gitjournal/setup/clone_auto_select.dart' show cloneRemote;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:universal_io/io.dart' as io;

class RepositoryManager with ChangeNotifier {
  var repoIds = <String>[];
  var currentId = DEFAULT_ID;

  GitJournalRepo? _repo;
  Object? _repoError;

  final String gitBaseDir;
  final String cacheDir;
  final SharedPreferences pref;

  RepositoryManager({
    required this.gitBaseDir,
    required this.cacheDir,
    required this.pref,
  }) {
    _load();
    Log.i("Repo Ids $repoIds");
    Log.i("Current Id $currentId");
  }

  GitJournalRepo? get currentRepo => _repo;
  Object? get currentRepoError => _repoError;

  Future<GitJournalRepo?> buildActiveRepository({
    bool loadFromCache = true,
    bool syncOnBoot = true,
    bool clearExisting = false,
  }) async {
    var repoCacheDir = p.join(cacheDir, currentId);

    // When clearExisting is true (e.g. after deleting a repo), null out
    // _repo immediately so the UI doesn't try to use deleted data.
    // Otherwise, keep the old repo visible while loading the new one –
    // this prevents a grey screen during repo switches from widgets.
    _repoError = null;
    if (clearExisting) {
      _repo = null;
      notifyListeners();
    }

    try {
      var newRepo = await GitJournalRepo.load(
        repoManager: this,
        gitBaseDir: gitBaseDir,
        cacheDir: repoCacheDir,
        pref: pref,
        id: currentId,
        loadFromCache: loadFromCache,
        syncOnBoot: syncOnBoot,
      );
      _repo = newRepo;
    } catch (ex, st) {
      Log.e("buildActiveRepo", ex: ex, stacktrace: st);
      _repoError = ex;
      if (clearExisting) {
        _repo = null;
      }
      notifyListeners();
      return null;
    }

    notifyListeners();
    return _repo!;
  }

  String repoFolderName(String id) {
    return pref.getString("${id}_$FOLDER_NAME_KEY") ?? "journal";
  }

  Future<String> addRepoAndSwitch() async {
    int i = repoIds.length;
    while (repoIds.contains(i.toString())) {
      i++;
    }

    var id = i.toString();
    repoIds.add(id);
    currentId = id;
    await _save();

    // Generate a default folder name!
    await pref.setString("${id}_$FOLDER_NAME_KEY", "repo_$id");
    Log.i("Creating new repo with id: $id and folder: repo_$id");

    await buildActiveRepository();
    return id;
  }

  Future<void> _save() async {
    await pref.setString("activeRepo", currentId);
    await pref.setStringList("gitRepos", repoIds);
  }

  /// Opens a repository that already exists on disk instead of creating a new
  /// one. Useful after a reinstall when the repo (and its
  /// `.gitjournal/settings.json`) still lives on an SD card.
  Future<String> openExistingRepo({
    required String storageLocation,
    required String folderName,
    bool syncOnBoot = true,
  }) async {
    final targetPath = p.normalize(p.join(storageLocation, folderName));

    // If this folder is already configured, just switch to it.
    for (final existingId in repoIds) {
      final existing = StorageConfig(existingId, pref);
      existing.load();
      final existingPath =
          p.normalize(await existing.buildRepoPath(gitBaseDir));
      if (existingPath == targetPath) {
        await setCurrentRepo(existingId);
        return existingId;
      }
    }

    int i = repoIds.length;
    while (repoIds.contains(i.toString())) {
      i++;
    }
    final id = i.toString();

    // Persist the location before loading: GitJournalRepo.load() reads it
    // from the preferences when building the repo path.
    final storageConfig = StorageConfig(id, pref);
    storageConfig
      ..folderName = folderName
      ..storeInternally = false
      ..storageLocation = storageLocation;
    await storageConfig.save();

    repoIds.add(id);
    currentId = id;
    await _save();

    await buildActiveRepository(syncOnBoot: syncOnBoot);
    return id;
  }

  /// Clones a repository from [remoteUrl] into a new local folder and
  /// registers it. Used when importing a backup on a device where the original
  /// repository folder is not present. The caller is responsible for switching
  /// to (or loading) the returned id afterwards.
  Future<String> cloneRepo({
    required String folderName,
    required String remoteUrl,
    required String sshPublicKey,
    required String sshPrivateKey,
    required String sshPassword,
    required String authorName,
    required String authorEmail,
    required void Function(GitTransferProgress) onProgress,
  }) async {
    int i = repoIds.length;
    while (repoIds.contains(i.toString())) {
      i++;
    }
    final id = i.toString();

    final uniqueName = await _uniqueFolderName(folderName);
    final storageConfig = StorageConfig(id, pref)
      ..folderName = uniqueName
      ..storeInternally = true
      ..storageLocation = '';
    await storageConfig.save();

    final repoPath = p.normalize(
      await storageConfig.buildRepoPath(gitBaseDir),
    );
    await io.Directory(repoPath).create(recursive: true);
    if (!GitRepository.isValidRepo(repoPath)) {
      GitRepository.init(repoPath, defaultBranch: DEFAULT_BRANCH);
    }

    await cloneRemote(
      cloneUrl: remoteUrl,
      remoteName: 'origin',
      repoPath: repoPath,
      sshPublicKey: sshPublicKey,
      sshPrivateKey: sshPrivateKey,
      sshPassword: sshPassword,
      authorName: authorName,
      authorEmail: authorEmail,
      progressUpdate: onProgress,
    );

    repoIds.add(id);
    await _save();
    return id;
  }

  /// Returns [preferred] if no existing repository uses it as a folder name,
  /// otherwise appends a numeric suffix until the name is free.
  Future<String> _uniqueFolderName(String preferred) async {
    final taken = <String>{};
    for (final existingId in repoIds) {
      taken.add(repoFolderName(existingId));
    }

    var candidate = preferred;
    var n = 2;
    while (taken.contains(candidate)) {
      candidate = '$preferred-$n';
      n++;
    }
    return candidate;
  }

  void _load() {
    currentId = pref.getString("activeRepo") ?? DEFAULT_ID;
    repoIds = pref.getStringList("gitRepos") ?? [DEFAULT_ID];
  }

  Future<void> setCurrentRepo(String id) async {
    assert(repoIds.contains(id));
    currentId = id;
    await _save();

    Log.i("Switching to repo with id: $id");
    await buildActiveRepository();
  }

  Future<void> deleteCurrent() async {
    Log.i("Deleting repo: $currentId");

    var i = repoIds.indexOf(currentId);
    await _repo?.delete();
    repoIds.removeAt(i);

    if (repoIds.isEmpty) {
      await addRepoAndSwitch();
      return;
    }

    i = i.clamp(0, repoIds.length - 1);
    currentId = repoIds[i];

    await _save();
    await buildActiveRepository(clearExisting: true);
  }

  Future<void> renameRepo(String id, String newName) async {
    assert(repoIds.contains(id));
    if (newName.isEmpty) return;

    await pref.setString("${id}_$FOLDER_NAME_KEY", newName);
    Log.i("Renamed repo $id to $newName");

    notifyListeners();
  }

  Future<void> deleteRepo(String id) async {
    assert(repoIds.contains(id));
    Log.i("Deleting repo: $id");

    // If deleting current repo, switch to another one first
    if (currentId == id) {
      await deleteCurrent();
      return;
    }

    // Delete the repo data on disk
    var repoDir = p.join(gitBaseDir, repoFolderName(id));
    try {
      var dir = io.Directory(repoDir);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (e) {
      Log.e("Failed to delete repo directory: $repoDir", ex: e);
    }

    // Clear shared preferences for this repo
    var keysToRemove = <String>[];
    for (var key in pref.getKeys()) {
      if (key.startsWith("${id}_")) {
        keysToRemove.add(key);
      }
    }
    for (var key in keysToRemove) {
      await pref.remove(key);
    }

    repoIds.remove(id);
    await _save();
    notifyListeners();
  }

  // Not sure when to call this!
  Future<void> cleanupInvalidRepos() async {
    var invalidIds = <String>[];
    for (var id in repoIds) {
      var exists = await GitJournalRepo.exists(
          gitBaseDir: gitBaseDir, pref: pref, id: id);
      if (!exists) {
        invalidIds.add(id);
      }
    }

    repoIds.removeWhere((id) => invalidIds.contains(id));
    notifyListeners();
    return _save();
  }
}
