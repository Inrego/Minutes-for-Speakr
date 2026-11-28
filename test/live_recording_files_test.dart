import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:speakr_app/api/models.dart';
import 'package:speakr_app/api/speakr_api.dart';
import 'package:speakr_app/services/recordings/live_recording_files.dart';

class _FakeApi extends SpeakrApi {
  _FakeApi({this.failUpload = false}) : super(Dio());

  final bool failUpload;
  final uploads = <({String path, DateTime? lastModified})>[];
  final patches = <int, Map<String, dynamic>>{};

  @override
  Future<Recording> uploadRecording({
    required File file,
    String? language,
    int? minSpeakers,
    int? maxSpeakers,
    List<int> tagIds = const [],
    int? folderId,
    DateTime? fileLastModified,
    String? notes,
    void Function(int sent, int total)? onProgress,
    Duration? sendTimeout,
  }) async {
    if (failUpload) throw SpeakrApiException(null, 'offline');
    uploads.add((path: file.path, lastModified: fileLastModified));
    return const Recording(id: 42);
  }

  @override
  Future<Recording> updateRecording(int id, Map<String, dynamic> patch) async {
    patches[id] = patch;
    return Recording(id: id);
  }
}

void main() {
  late Directory durable;
  late Directory cache;
  final now = DateTime(2026, 11, 28, 12);
  final old = now.subtract(const Duration(hours: 3));

  setUp(() async {
    durable = await Directory.systemTemp.createTemp('recovery_durable');
    cache = await Directory.systemTemp.createTemp('recovery_cache');
  });

  tearDown(() async {
    await durable.delete(recursive: true);
    await cache.delete(recursive: true);
  });

  Future<File> write(Directory dir, String name,
      {int bytes = 16, DateTime? modified}) async {
    final f = File(p.join(dir.path, name));
    await f.writeAsBytes(List.filled(bytes, 1));
    await f.setLastModified(modified ?? old);
    return f;
  }

  String ts(DateTime t) => '${t.millisecondsSinceEpoch}';

  test('finds recordings in both the durable and the old cache location, '
      'newest first', () async {
    final a = DateTime(2026, 11, 27, 9);
    final b = DateTime(2026, 11, 28, 8);
    await write(cache, 'speakr_${ts(a)}.m4a');
    await write(durable, 'speakr_${ts(b)}.mp4');

    final found = await findOrphanRecordings(dirs: [durable, cache], now: now);

    expect(found.map((r) => r.name),
        ['speakr_${ts(b)}.mp4', 'speakr_${ts(a)}.m4a']);
    expect(found.first.startedAt, b);
    expect(found.first.isVideo, isTrue);
    expect(found.last.isVideo, isFalse);
    expect(found.last.bytes, 16);
  });

  test('ignores files that are not live recordings', () async {
    await write(cache, 'other.m4a');
    await write(cache, 'speakr_abc.m4a');
    await write(cache, 'speakr_${ts(old)}.wav');
    await write(cache, 'speakr_${ts(old)}.m4a.part');
    await Directory(p.join(cache.path, 'speakr_upload_123')).create();

    expect(await findOrphanRecordings(dirs: [cache], now: now), isEmpty);
  });

  test('skips empty files', () async {
    await write(cache, 'speakr_${ts(old)}.m4a', bytes: 0);
    expect(await findOrphanRecordings(dirs: [cache], now: now), isEmpty);
  });

  test('never offers the file the live session owns', () async {
    final active = await write(durable, 'speakr_${ts(now)}.m4a');
    final orphan = await write(durable, 'speakr_${ts(old)}.m4a');

    final found = await findOrphanRecordings(
      dirs: [durable],
      activePath: active.path,
      sessionActive: true,
      now: now,
    );

    expect(found.map((r) => r.file.path), [orphan.path]);
  });

  test('skips very recent files only while a session is running', () async {
    await write(durable, 'speakr_${ts(now)}.m4a',
        modified: now.subtract(const Duration(seconds: 30)));

    expect(
      await findOrphanRecordings(
          dirs: [durable], sessionActive: true, now: now),
      isEmpty,
    );
    expect(
      await findOrphanRecordings(dirs: [durable], now: now),
      hasLength(1),
    );
  });

  test('tolerates a missing directory and lists a directory once', () async {
    await write(cache, 'speakr_${ts(old)}.m4a');
    final missing = Directory(p.join(durable.path, 'nope'));

    final found =
        await findOrphanRecordings(dirs: [missing, cache, cache], now: now);

    expect(found, hasLength(1));
  });

  group('uploadOrphanRecording', () {
    Future<OrphanRecording> orphan() async {
      final started = DateTime.utc(2026, 11, 27, 9, 30);
      await write(cache, 'speakr_${ts(started)}.m4a');
      return (await findOrphanRecordings(dirs: [cache], now: now)).single;
    }

    test('uploads, dates the recording by its start and deletes the file',
        () async {
      final r = await orphan();
      final api = _FakeApi();

      final uploaded = await uploadOrphanRecording(api, r);

      expect(uploaded.id, 42);
      expect(api.uploads.single.path, r.file.path);
      expect(api.uploads.single.lastModified, r.modified);
      expect(api.patches[42],
          {'meeting_date': '2026-11-27T09:30:00.000Z'});
      expect(await r.file.exists(), isFalse);
    });

    test('keeps the file when the upload fails', () async {
      final r = await orphan();

      await expectLater(
        uploadOrphanRecording(_FakeApi(failUpload: true), r),
        throwsA(isA<SpeakrApiException>()),
      );
      expect(await r.file.exists(), isTrue);
    });
  });
}
