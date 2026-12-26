import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

import 'server_api.dart';

class OfflineFile {
  const OfflineFile({
    required this.key,
    required this.server,
    required this.path,
    required this.volume,
    required this.name,
    required this.size,
    required this.modified,
    required this.localPath,
    required this.accessedAt,
  });

  final String key;
  final String server;
  final String path;
  final String? volume;
  final String name;
  final int size;
  final String modified;
  final String localPath;
  final DateTime accessedAt;

  FileEntry get entry => FileEntry(
        name: name,
        type: 'file',
        size: size,
        modified: modified,
      );

  Map<String, Object?> toJson() => {
        'key': key,
        'server': server,
        'path': path,
        'volume': volume,
        'name': name,
        'size': size,
        'modified': modified,
        'localPath': localPath,
        'accessedAt': accessedAt.toIso8601String(),
      };

  factory OfflineFile.fromJson(Map<String, dynamic> json) => OfflineFile(
        key: json['key'] as String,
        server: json['server'] as String,
        path: json['path'] as String,
        volume: json['volume'] as String?,
        name: json['name'] as String,
        size: (json['size'] as num).toInt(),
        modified: json['modified'] as String? ?? '',
        localPath: json['localPath'] as String,
        accessedAt: DateTime.tryParse(json['accessedAt'] as String? ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
      );
}

/// Persistent, app-private LRU cache. Cached bytes are the original server
/// response; this service never transcodes, recompresses, or rewrites content.
class OfflineFileCache {
  OfflineFileCache({this.maxBytes = 512 * 1024 * 1024});

  final int maxBytes;
  // All cache handles in this Dart isolate must share one index snapshot.
  // Search and playback create separate OfflineFileCache instances; keeping
  // state per instance lets an older handle overwrite newer removals.
  static final Map<String, OfflineFile> _entries = {};
  static Future<void>? _loading;
  static Directory? _directory;
  static Future<void> _persistTail = Future<void>.value();
  static Future<void> _mutationTail = Future<void>.value();
  static final Map<String, Future<OfflineFile>> _inFlight = {};
  static final Map<String, int> _keyGenerations = {};
  static final Map<String, int> _serverGenerations = {};
  static int _globalGeneration = 0;

  Future<T> _mutate<T>(Future<T> Function() action) {
    final result = Completer<T>();
    _mutationTail = _mutationTail.then((_) async {
      try {
        result.complete(await action());
      } catch (error, stackTrace) {
        result.completeError(error, stackTrace);
      }
    });
    return result.future;
  }

  Future<void> _deleteIfPresent(String path) async {
    final file = File(path);
    if (await file.exists()) await file.delete();
  }

  // Cleanup happens after the new index is durable. A filesystem cleanup
  // failure must not roll back a committed index after some victims are gone.
  Future<void> _deleteIfPresentBestEffort(String path) async {
    try {
      await _deleteIfPresent(path);
    } catch (_) {
      // Stale cache files are harmless and can be cleaned up on a later pass.
    }
  }

  Future<Directory> _root() async {
    final cached = _directory;
    if (cached != null) return cached;
    final support = await getApplicationSupportDirectory();
    final root = Directory('${support.path}/pocketlink/offline-cache');
    final legacy = Directory('${support.path}/homeserver/offline-cache');
    await root.parent.create(recursive: true);
    if (!await root.exists() && await legacy.exists()) {
      await legacy.rename(root.path);
    }
    await root.create(recursive: true);
    _directory = root;
    return root;
  }

  String serverId(ServerApi api) => sha256
      .convert(utf8.encode('${api.baseUrl}|${api.mediaHeaders['Authorization']}'))
      .toString();

  String _key(String server, String? volume, String path) =>
      sha256.convert(utf8.encode('$server|${volume ?? 'internal'}|$path')).toString();

  Future<void> _ensureLoaded() async {
    final pending = _loading;
    if (pending != null) return pending;

    final loading = () async {
      final root = await _root();
      final index = File('${root.path}/index.json');
      if (!await index.exists()) return;

      // Treat invalid JSON or invalid records as a corrupt index, but do not
      // swallow filesystem errors. In particular, a transient read/exists
      // failure must leave initialization retryable on the next operation.
      late final List<OfflineFile> decodedEntries;
      try {
        final decoded = jsonDecode(await index.readAsString()) as List<dynamic>;
        decodedEntries = decoded
            .map((item) => OfflineFile.fromJson(item as Map<String, dynamic>))
            .toList(growable: false);
      } on FormatException {
        _entries.clear();
        return;
      } on TypeError {
        _entries.clear();
        return;
      }

      final loadedEntries = <String, OfflineFile>{};
      final cacheRootPath = root.absolute.path;
      for (final entry in decodedEntries) {
        // A malformed negative size would reduce aggregate usage and could
        // bypass LRU capacity accounting. Ignore that record without deleting
        // its file; the next successful index write will omit it.
        if (entry.size < 0) continue;
        final localFile = File(entry.localPath);
        // The index is app-private, but it can still be stale, corrupted, or
        // manually modified. Never allow its paths to make cache cleanup
        // operate on files outside PocketLink's cache directory.
        if (localFile.absolute.parent.path != cacheRootPath) continue;
        if (!await localFile.exists()) {
          // A process can stop after the old target is moved aside but before
          // the downloaded replacement is renamed into place. The durable
          // index still points at the old target, so restore its backup.
          final backupPrefix = '${localFile.path}.previous.';
          File? newestBackup;
          var newestTimestamp = -1;
          await for (final entity in root.list(followLinks: false)) {
            if (entity is! File) continue;
            final backupPath = entity.path;
            if (!backupPath.startsWith(backupPrefix)) continue;
            final suffix = backupPath.substring(backupPrefix.length);
            final timestamp = int.tryParse(suffix);
            if (timestamp == null || timestamp <= newestTimestamp) continue;
            if (entity.absolute.parent.path != cacheRootPath) continue;
            newestBackup = entity;
            newestTimestamp = timestamp;
          }
          if (newestBackup != null) {
            await newestBackup.rename(localFile.path);
          }
        }
        if (await localFile.exists()) {
          loadedEntries[entry.key] = entry;
        }
      }
      _entries
        ..clear()
        ..addAll(loadedEntries);
    }();
    _loading = loading;
    try {
      await loading;
    } catch (_) {
      // A transient directory or filesystem failure must not poison the cache
      // for the rest of this process. Allow a later call to retry loading.
      if (identical(_loading, loading)) _loading = null;
      rethrow;
    }
  }

  Future<void> _persist() {
    final write = _persistTail.then((_) async {
      final root = await _root();
      final target = File('${root.path}/index.json');
      final temp = File('${root.path}/index.json.tmp');
      await temp.writeAsString(
        jsonEncode(_entries.values.map((e) => e.toJson()).toList()),
        flush: true,
      );
      await temp.rename(target.path);
    });
    _persistTail = write.catchError((Object _) {});
    return write;
  }

  Future<List<OfflineFile>> list({String? server}) async {
    await _ensureLoaded();
    // Reads must wait for in-progress mutations to commit or roll back. Without
    // this, callers can briefly observe entries whose index write later fails.
    return _mutate(() async {
      return _entries.values
          .where((e) => server == null || e.server == server)
          .toList()
        ..sort((a, b) => b.accessedAt.compareTo(a.accessedAt));
    });
  }

  Future<OfflineFile?> find(String server, String? volume, String path) async {
    await _ensureLoaded();
    final key = _key(server, volume, path);
    return _mutate(() async {
      final entry = _entries[key];
      if (entry == null) return null;
      if (!await File(entry.localPath).exists()) {
        _entries.remove(key);
        try {
          await _persist();
        } catch (_) {
          _entries[key] = entry;
          rethrow;
        }
        return null;
      }
      final touched = OfflineFile(
        key: entry.key, server: entry.server, path: entry.path,
        volume: entry.volume, name: entry.name, size: entry.size,
        modified: entry.modified, localPath: entry.localPath,
        accessedAt: DateTime.now(),
      );
      _entries[key] = touched;
      try {
        await _persist();
      } catch (_) {
        _entries[key] = entry;
        rethrow;
      }
      return touched;
    });
  }

  Future<OfflineFile> cache({
    required ServerApi api, required String path, required String name,
    required int size, required String modified, String? volume,
  }) async {
    if (size < 0 || size > maxBytes) {
      throw StateError('This file is larger than the offline cache limit.');
    }
    await _ensureLoaded();
    final server = serverId(api);
    final key = _key(server, volume, path);
    final keyGeneration = _keyGenerations[key] ?? 0;
    final serverGeneration = _serverGenerations[server] ?? 0;
    final globalGeneration = _globalGeneration;
    final existing = await _mutate(() async {
      final entry = _entries[key];
      if (entry == null) return null;
      if (!await File(entry.localPath).exists()) {
        _entries.remove(key);
        try {
          await _persist();
        } catch (_) {
          _entries[key] = entry;
          rethrow;
        }
        return null;
      }
      final touched = OfflineFile(
        key: entry.key, server: entry.server, path: entry.path,
        volume: entry.volume, name: entry.name, size: entry.size,
        modified: entry.modified, localPath: entry.localPath,
        accessedAt: DateTime.now(),
      );
      _entries[key] = touched;
      try {
        await _persist();
      } catch (_) {
        _entries[key] = entry;
        rethrow;
      }
      return touched;
    });
    if (existing != null) return existing;
    final pending = _inFlight[key];
    if (pending != null) return pending;
    final operation = _downloadAndCommit(
      api: api, server: server, key: key, path: path, name: name,
      modified: modified, volume: volume, keyGeneration: keyGeneration,
      serverGeneration: serverGeneration, globalGeneration: globalGeneration,
    );
    _inFlight[key] = operation;
    try {
      return await operation;
    } finally {
      if (identical(_inFlight[key], operation)) _inFlight.remove(key);
    }
  }

  Future<OfflineFile> _downloadAndCommit({
    required ServerApi api, required String server, required String key,
    required String path, required String name, required String modified,
    required String? volume, required int keyGeneration,
    required int serverGeneration, required int globalGeneration,
  }) async {
    final root = await _root();
    final extension = name.contains('.')
        ? name.substring(name.lastIndexOf('.') + 1).toLowerCase() : '';
    final validExtension = extension.isNotEmpty && extension.length <= 12 &&
        extension.runes.every((value) =>
            (value >= 48 && value <= 57) || (value >= 97 && value <= 122));
    final safeExtension = validExtension ? extension : 'bin';
    final target = File('${root.path}/$key.$safeExtension');
    final temp = File('${root.path}/$key.${DateTime.now().microsecondsSinceEpoch}.${identityHashCode(Object())}.part');
    try {
      final downloadToken = CancelToken();
      try {
        await api.downloadToFile(
          path,
          temp.path,
          volume: volume,
          cancelToken: downloadToken,
          onReceiveProgress: (received, _) {
            if (received > maxBytes && !downloadToken.isCancelled) {
              downloadToken.cancel('Offline cache file exceeds its size limit.');
            }
          },
        );
      } on DioException {
        if (downloadToken.isCancelled) {
          throw StateError('Downloaded file exceeds the offline cache limit.');
        }
        rethrow;
      }
      final actualSize = await temp.length();
      if (actualSize > maxBytes) {
        throw StateError('Downloaded file exceeds the offline cache limit.');
      }
      return await _mutate(() async {
        if ((_keyGenerations[key] ?? 0) != keyGeneration ||
            (_serverGenerations[server] ?? 0) != serverGeneration ||
            _globalGeneration != globalGeneration) {
          throw StateError('The offline cache request was invalidated.');
        }
        final previous = _entries[key];
        var used = _entries.values.fold<int>(0, (sum, item) => sum + item.size) -
            (previous?.size ?? 0);
        final victims = _entries.values.where((item) => item.key != key).toList()
          ..sort((a, b) => a.accessedAt.compareTo(b.accessedAt));
        final evicted = <OfflineFile>[];
        for (final victim in victims) {
          if (used + actualSize <= maxBytes) break;
          evicted.add(victim);
          used -= victim.size;
        }
        if (used + actualSize > maxBytes) {
          throw StateError('Not enough space in the offline cache.');
        }
        final hadTarget = await target.exists();
        final backup = hadTarget
            ? File('${target.path}.previous.${DateTime.now().microsecondsSinceEpoch}')
            : null;
        if (backup != null) await target.rename(backup.path);
        try {
          await temp.rename(target.path);
          for (final victim in evicted) { _entries.remove(victim.key); }
          final entry = OfflineFile(
            key: key, server: server, path: path, volume: volume, name: name,
            size: actualSize, modified: modified, localPath: target.path,
            accessedAt: DateTime.now(),
          );
          _entries[key] = entry;
          await _persist();
          for (final victim in evicted) {
            await _deleteIfPresentBestEffort(victim.localPath);
          }
          if (previous != null && previous.localPath != target.path) {
            await _deleteIfPresentBestEffort(previous.localPath);
          }
          if (backup != null) {
            await _deleteIfPresentBestEffort(backup.path);
          }
          return entry;
        } catch (_) {
          await _deleteIfPresent(target.path);
          if (backup != null && await backup.exists()) await backup.rename(target.path);
          if (previous == null) { _entries.remove(key); } else { _entries[key] = previous; }
          for (final victim in evicted) { _entries[victim.key] = victim; }
          rethrow;
        }
      });
    } finally {
      await _deleteIfPresent(temp.path);
    }
  }
  Future<void> remove(String server, String? volume, String path) async {
    await _ensureLoaded();
    final key = _key(server, volume, path);
    _keyGenerations[key] = (_keyGenerations[key] ?? 0) + 1;
    await _mutate(() async {
      final entry = _entries.remove(key);
      if (entry != null) {
        // Commit removal before deleting bytes. A stale file is safer than
        // allowing an index entry to reappear after cleanup fails.
        try {
          await _persist();
        } catch (_) {
          _entries[key] = entry;
          rethrow;
        }
        await _deleteIfPresentBestEffort(entry.localPath);
      }
    });
  }

  Future<void> clear({String? server}) async {
    await _ensureLoaded();
    if (server == null) {
      _globalGeneration++;
    } else {
      _serverGenerations[server] = (_serverGenerations[server] ?? 0) + 1;
    }
    await _mutate(() async {
      final selected = _entries.values
          .where((entry) => server == null || entry.server == server)
          .toList();
      for (final entry in selected) {
        _entries.remove(entry.key);
      }
      // Persist the new index before removing bytes. If persistence fails,
      // restore the in-memory snapshot and leave the files untouched.
      try {
        await _persist();
      } catch (_) {
        for (final entry in selected) {
          _entries[entry.key] = entry;
        }
        rethrow;
      }
      for (final entry in selected) {
        await _deleteIfPresentBestEffort(entry.localPath);
      }
    });
  }
}
