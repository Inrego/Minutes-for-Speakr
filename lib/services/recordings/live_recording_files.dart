import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../api/models.dart';
import '../../api/speakr_api.dart';

/// Where live recordings are written, and how leftovers are found again.
///
/// Live recordings used to go to `getTemporaryDirectory()`. On Android that
/// is the app cache, which the OS may purge under storage pressure, and a
/// file orphaned there (issue #16) could not be reached by the user at all.
/// They now go to `<application support>/recordings`:
/// - Android: `<filesDir>/recordings` (app-private, never purged by the OS,
///   no storage permission; excluded from Auto Backup in
///   `res/xml/backup_rules.xml` and `res/xml/data_extraction_rules.xml`).
/// - iOS: `Library/Application Support/recordings` (app-private, not purged).
/// - Windows: `%APPDATA%\<company>\<product>\recordings`.
const liveRecordingsDirName = 'recordings';

/// The durable directory for live recordings, created on first use.
Future<Directory> liveRecordingsDirectory() async {
  final support = await getApplicationSupportDirectory();
  final dir = Directory(p.join(support.path, liveRecordingsDirName));
  await dir.create(recursive: true);
  return dir;
}

/// Directories that may hold leftover live recordings: the durable one,
/// plus the cache where versions up to 0.3.1 wrote them, so a file
/// orphaned before the update is still found.
Future<List<Directory>> recoveryScanDirectories() async {
  final dirs = <Directory>[];
  try {
    dirs.add(await liveRecordingsDirectory());
  } catch (e) {
    debugPrint('[recovery] no support directory: $e');
  }
  try {
    dirs.add(await getTemporaryDirectory());
  } catch (e) {
    debugPrint('[recovery] no temporary directory: $e');
  }
  return dirs;
}

/// The file the current live session writes to, from the moment the
/// recorder is asked to start until the session is uploaded, discarded or
/// fails to start. Null when no session owns a file. Recovery never offers
/// this file: the session may still be writing it, or Save may still
/// upload it after a failed attempt.
final liveSessionPathProvider = StateProvider<String?>((_) => null);

/// Only the app's own live-recording names (`speakr_<epoch ms>.m4a|mp4`).
/// Strict on purpose: on Windows the old location is the shared %TEMP%.
final _recordingName = RegExp(r'^speakr_(\d{10,})\.(m4a|mp4)$');

/// A live recording that no session owns any more.
class OrphanRecording {
  const OrphanRecording({
    required this.file,
    required this.bytes,
    required this.modified,
    required this.startedAt,
  });

  final File file;
  final int bytes;
  final DateTime modified;

  /// When the recording started, from the timestamp in its file name.
  final DateTime startedAt;

  String get name => p.basename(file.path);
  bool get isVideo => file.path.toLowerCase().endsWith('.mp4');
}

/// How recently a file must have been written to be treated as possibly
/// in use while a session is running.
const recentWhileRecording = Duration(minutes: 2);

/// Lists leftover live recordings in [dirs], newest first.
///
/// Skips [activePath] (the current session's file), empty files, and,
/// while [sessionActive], files modified within [recentWhileRecording] of
/// [now], in case a session is writing a file it has not published yet.
Future<List<OrphanRecording>> findOrphanRecordings({
  required Iterable<Directory> dirs,
  String? activePath,
  bool sessionActive = false,
  DateTime? now,
}) async {
  final clock = now ?? DateTime.now();
  final active = activePath == null ? null : _key(activePath);
  final seen = <String>{};
  final found = <OrphanRecording>[];
  for (final dir in dirs) {
    if (!await dir.exists()) continue;
    List<FileSystemEntity> entries;
    try {
      entries = await dir.list(followLinks: false).toList();
    } catch (e) {
      debugPrint('[recovery] cannot list ${dir.path}: $e');
      continue;
    }
    for (final entry in entries) {
      if (entry is! File) continue;
      final match = _recordingName.firstMatch(p.basename(entry.path));
      if (match == null) continue;
      final key = _key(entry.path);
      if (key == active || !seen.add(key)) continue;
      FileStat stat;
      try {
        stat = await entry.stat();
      } catch (_) {
        continue;
      }
      if (stat.size <= 0) continue;
      if (sessionActive && clock.difference(stat.modified) < recentWhileRecording) {
        continue;
      }
      found.add(OrphanRecording(
        file: entry,
        bytes: stat.size,
        modified: stat.modified,
        startedAt:
            DateTime.fromMillisecondsSinceEpoch(int.parse(match.group(1)!)),
      ));
    }
  }
  found.sort((a, b) => b.startedAt.compareTo(a.startedAt));
  return found;
}

String _key(String path) {
  final normalized = p.normalize(p.absolute(path));
  return Platform.isWindows ? normalized.toLowerCase() : normalized;
}

/// Leftover recordings right now, excluding the live session's file.
final orphanRecordingsProvider =
    FutureProvider.autoDispose<List<OrphanRecording>>((ref) async {
  final activePath = ref.watch(liveSessionPathProvider);
  return findOrphanRecordings(
    dirs: await recoveryScanDirectories(),
    activePath: activePath,
    sessionActive: activePath != null,
  );
});

/// Uploads [recording] through the normal upload endpoint, dates it by
/// when it started, and deletes the local file once the server has it.
Future<Recording> uploadOrphanRecording(
  SpeakrApi api,
  OrphanRecording recording, {
  void Function(int sent, int total)? onProgress,
}) async {
  final uploaded = await api.uploadRecording(
    file: recording.file,
    fileLastModified: recording.modified,
    onProgress: onProgress,
    // Same allowance as a live Save of a video session; an orphan can be
    // hours long and the default 5 min send timeout would cut it off.
    sendTimeout: const Duration(hours: 2),
  );
  try {
    await api.updateRecording(uploaded.id, {
      'meeting_date': recording.startedAt.toUtc().toIso8601String(),
    });
  } catch (e) {
    debugPrint('[recovery] meeting_date PATCH failed for ${uploaded.id}: $e');
  }
  try {
    await recording.file.delete();
  } catch (e) {
    debugPrint('[recovery] could not delete ${recording.file.path}: $e');
  }
  return uploaded;
}
