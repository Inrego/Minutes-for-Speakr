import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speakr_app/api/models.dart';
import 'package:speakr_app/api/speakr_api.dart';
import 'package:speakr_app/features/auto_upload/auto_upload_settings.dart';
import 'package:speakr_app/features/auto_upload/auto_upload_settings_store.dart';
import 'package:speakr_app/features/auto_upload/auto_upload_worker.dart';

/// Records uploads instead of hitting a server.
class _FakeApi extends SpeakrApi {
  _FakeApi() : super(Dio());

  final uploadedNames = <String>[];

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
    uploadedNames.add(p.basename(file.path));
    return Recording(id: uploadedNames.length);
  }

  @override
  Future<Recording> updateRecording(int id, Map<String, dynamic> patch) async =>
      Recording(id: id);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late _FakeApi api;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('auto_upload_worker_test_');
    api = _FakeApi();
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  /// A file old enough to pass the 30 s "still being written" grace.
  File writeRecording(String name, String content, {DateTime? modified}) {
    final f = File(p.join(dir.path, name))..writeAsStringSync(content);
    f.setLastModifiedSync(
      modified ?? DateTime.now().subtract(const Duration(minutes: 5)),
    );
    return f;
  }

  Future<AutoUploadSettingsStore> configure(Map<String, Object?> folder) async {
    SharedPreferences.setMockInitialValues({
      'auto_upload.folders': jsonEncode([
        {'id': 'f1', 'enabled': true, 'folderPath': dir.path, ...folder},
      ]),
    });
    return AutoUploadSettingsStore.open();
  }

  Future<void> scan() => runAutoUploadScan(
        trigger: 'test',
        api: api,
        stableRestat: Duration.zero,
      );

  group('deleteAfterUpload OFF', () {
    test('keeps the file and does not upload it again on later scans',
        () async {
      final store = await configure({'deleteAfterUpload': false});
      final f = writeRecording('call.m4a', 'audio');

      await scan();
      expect(api.uploadedNames, ['call.m4a']);
      expect(f.existsSync(), isTrue);
      expect(store.readUploadedFiles().keys, [f.path]);
      expect(store.readFileErrors(), isEmpty);

      await scan();
      await scan();
      expect(api.uploadedNames, ['call.m4a'], reason: 'no re-upload');
      expect(f.existsSync(), isTrue);
    });

    test('a replaced file at the same path uploads again', () async {
      await configure({'deleteAfterUpload': false});
      final f = writeRecording('call.m4a', 'audio');
      await scan();

      writeRecording(
        'call.m4a',
        'different audio',
        modified: DateTime.now().subtract(const Duration(minutes: 1)),
      );
      await scan();
      expect(api.uploadedNames, ['call.m4a', 'call.m4a']);
      expect(f.existsSync(), isTrue);
    });

    test('same size but a new mtime counts as a new file', () async {
      await configure({'deleteAfterUpload': false});
      writeRecording('a.m4a', 'xxxx');
      await scan();
      writeRecording(
        'a.m4a',
        'yyyy',
        modified: DateTime.now().subtract(const Duration(minutes: 2)),
      );
      await scan();
      expect(api.uploadedNames, ['a.m4a', 'a.m4a']);
    });

    test('the record is pruned once the user removes the file', () async {
      final store = await configure({'deleteAfterUpload': false});
      final f = writeRecording('call.m4a', 'audio');
      await scan();
      f.deleteSync();
      await scan();
      expect(store.readUploadedFiles(), isEmpty);
    });
  });

  test('a disabled folder keeps its markers, so re-enabling it does not '
      're-upload', () async {
    final other = await Directory.systemTemp.createTemp('auto_upload_other_');
    addTearDown(() => other.delete(recursive: true));
    final store = await configure({'deleteAfterUpload': false});
    writeRecording('call.m4a', 'audio');
    await scan();
    expect(api.uploadedNames, ['call.m4a']);

    final f1 = store.readAll().single;
    final f2 = FolderUploadConfig.newEntry(folderPath: other.path);
    await store.writeAll([f1.copyWith(enabled: false), f2]);
    await scan();
    expect(store.readUploadedFiles(), isNotEmpty);

    await store.writeAll([f1, f2]);
    await scan();
    expect(api.uploadedNames, ['call.m4a'], reason: 'no re-upload');
  });

  group('deleteAfterUpload ON', () {
    test('deletes the file after upload and leaves no record', () async {
      final store = await configure({'deleteAfterUpload': true});
      final f = writeRecording('call.m4a', 'audio');

      await scan();
      expect(api.uploadedNames, ['call.m4a']);
      expect(f.existsSync(), isFalse);
      expect(store.readUploadedFiles(), isEmpty);
    });

    test('legacy config (no key) still deletes after upload', () async {
      await configure({});
      final f = writeRecording('call.m4a', 'audio');
      await scan();
      expect(api.uploadedNames, ['call.m4a']);
      expect(f.existsSync(), isFalse);
    });

    test('a legacy size-only marker deletes the copy without re-uploading',
        () async {
      SharedPreferences.setMockInitialValues({});
      final f = writeRecording('call.m4a', 'audio');
      SharedPreferences.setMockInitialValues({
        'auto_upload.folders': jsonEncode([
          {'id': 'f1', 'enabled': true, 'folderPath': dir.path},
        ]),
        'auto_upload.uploaded_files':
            jsonEncode({f.path: '${f.lengthSync()}'}),
      });
      await scan();
      expect(api.uploadedNames, isEmpty);
      expect(f.existsSync(), isFalse);
    });
  });
}
