import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:speakr_app/api/auth_interceptor.dart';
import 'package:speakr_app/api/models.dart';
import 'package:speakr_app/api/speakr_api.dart';
import 'package:speakr_app/features/detail/detail_actions.dart';
import 'package:speakr_app/services/credentials_store.dart';
import 'package:speakr_app/services/export/audio_exporter.dart';
import 'package:speakr_app/services/export/recording_export.dart';

class _FakeCreds extends CredentialsStore {
  @override
  Future<SpeakrCredentials?> read() async => const SpeakrCredentials(
    baseUrl: 'https://speakr.test',
    token: 'secret-token',
  );
}

/// Serves one canned response and records the request it got.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter({
    this.status = 200,
    this.body = const [1, 2, 3, 4, 5],
    this.headers = const {},
  });

  final int status;
  final List<int> body;
  final Map<String, List<String>> headers;
  RequestOptions? request;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    request = options;
    return ResponseBody.fromBytes(
      Uint8List.fromList(body),
      status,
      headers: headers,
    );
  }

  @override
  void close({bool force = false}) {}
}

/// Records what it was asked to export, with the bytes at that moment.
class _RecordingExporter implements AudioExporter {
  _RecordingExporter(this.root);
  final Directory root;
  final released = <Directory>[];
  String? exportedName;
  List<int>? exportedBytes;
  String? exportedPath;

  @override
  bool get isSupported => true;
  @override
  bool get usesShareSheet => true;

  @override
  Future<Directory> createStagingDir() => root.createTemp('stage_');

  @override
  Future<ExportResult> export(
    ExportSource source, {
    required String fileName,
  }) async {
    final file = (source as FileExportSource).file;
    exportedName = fileName;
    exportedPath = file.path;
    exportedBytes = await file.readAsBytes();
    return ExportResult.shared;
  }

  @override
  Future<void> releaseStagingDir(Directory dir) async => released.add(dir);
}

SpeakrApi _api(_FakeAdapter adapter) {
  final dio = Dio()..httpClientAdapter = adapter;
  dio.interceptors.add(AuthInterceptor(_FakeCreds()));
  return SpeakrApi(dio);
}

void main() {
  late Directory tmp;
  setUp(() async => tmp = await Directory.systemTemp.createTemp('export_t_'));
  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  group('file naming', () {
    test('content type maps to extension, ignoring parameters/case', () {
      expect(extensionForContentType('audio/mpeg'), '.mp3');
      expect(extensionForContentType('Audio/MP4; charset=binary'), '.m4a');
      expect(extensionForContentType('video/webm'), '.webm');
      expect(extensionForContentType('application/x-unknown'), isNull);
      expect(extensionForContentType(null), isNull);
    });

    test('Content-Disposition filename forms', () {
      expect(
        filenameFromContentDisposition('attachment; filename="a b.mp3"'),
        'a b.mp3',
      );
      expect(
        filenameFromContentDisposition('attachment; filename=plain.wav'),
        'plain.wav',
      );
      expect(
        filenameFromContentDisposition(
          "attachment; filename=\"fallback.mp3\"; filename*=UTF-8''m%C3%B8de.m4a",
        ),
        'møde.m4a',
      );
      expect(filenameFromContentDisposition('inline'), isNull);
      expect(filenameFromContentDisposition(null), isNull);
    });

    test('sanitizeFileName strips reserved characters and trailing dots', () {
      expect(sanitizeFileName('Q3: plan/review?'), 'Q3 plan review');
      expect(sanitizeFileName('  notes.. '), 'notes');
      expect(sanitizeFileName('a\\b|c*"d"<e>'), 'a b c d e');
      expect(sanitizeFileName('///'), '');
      expect(sanitizeFileName('x' * 300).length, 120);
    });

    test('server-served extension wins over the original upload', () {
      expect(
        suggestedRecordingFileName(
          id: 1,
          title: 'Weekly sync',
          originalFilename: 'raw.wav',
          contentType: 'audio/mpeg',
        ),
        'Weekly sync.mp3',
      );
      expect(
        suggestedRecordingFileName(
          id: 1,
          title: 'Weekly sync',
          contentType: 'audio/mpeg',
          contentDisposition: 'attachment; filename="x.m4a"',
        ),
        'Weekly sync.m4a',
      );
    });

    test('falls back to original name, then recording-<id>', () {
      expect(
        suggestedRecordingFileName(id: 9, originalFilename: 'call 1.ogg'),
        'call 1.ogg',
      );
      expect(
        suggestedRecordingFileName(id: 9, title: '  ', contentType: 'audio/wav'),
        'recording-9.wav',
      );
      expect(suggestedRecordingFileName(id: 9), 'recording-9');
    });

    test('does not double an extension already in the title', () {
      expect(
        suggestedRecordingFileName(
          id: 2,
          title: 'meeting.mp3',
          contentType: 'audio/mpeg',
        ),
        'meeting.mp3',
      );
    });
  });

  group('exportRemoteRecording', () {
    test('downloads with auth headers (not in the URL), names, exports, '
        'releases staging', () async {
      final adapter = _FakeAdapter(
        headers: {
          'content-type': ['audio/mpeg'],
        },
      );
      final exporter = _RecordingExporter(tmp);
      var downloadedCalled = false;

      final result = await exportRemoteRecording(
        api: _api(adapter),
        exporter: exporter,
        recording: const Recording(id: 42, title: 'Board: Q3'),
        onDownloaded: () => downloadedCalled = true,
      );

      expect(result.outcome, ExportOutcome.shared);
      final req = adapter.request!;
      expect(req.uri.toString(), 'https://speakr.test/api/v1/recordings/42/audio');
      expect(req.uri.toString(), isNot(contains('secret-token')));
      expect(req.headers['X-API-Token'], 'secret-token');
      expect(req.headers['Accept'], '*/*');
      expect(exporter.exportedName, 'Board Q3.mp3');
      expect(p.basename(exporter.exportedPath!), 'Board Q3.mp3');
      expect(exporter.exportedBytes, [1, 2, 3, 4, 5]);
      expect(downloadedCalled, isTrue);
      expect(exporter.released, hasLength(1));
    });

    test('server error surfaces as SpeakrApiException and still releases '
        'staging', () async {
      final exporter = _RecordingExporter(tmp);
      await expectLater(
        exportRemoteRecording(
          api: _api(_FakeAdapter(status: 404, body: const [])),
          exporter: exporter,
          recording: const Recording(id: 1),
        ),
        throwsA(
          isA<SpeakrApiException>().having((e) => e.statusCode, 'status', 404),
        ),
      );
      expect(exporter.exportedName, isNull);
      expect(exporter.released, hasLength(1));
    });
  });

  test('other requests still default Accept to JSON', () async {
    final adapter = _FakeAdapter(
      body: '{"status":"COMPLETED"}'.codeUnits,
      headers: {
        'content-type': ['application/json'],
      },
    );
    await _api(adapter).getStatus(1);
    expect(adapter.request!.headers['Accept'], 'application/json');
  });

  group('WindowsSaveDialogExporter', () {
    late File source;
    setUp(() async {
      source = File(p.join(tmp.path, 'src.m4a'));
      await source.writeAsBytes([9, 8, 7]);
    });

    test('copies to the picked path and suggests the name', () async {
      String? suggested;
      final dest = p.join(tmp.path, 'out', 'saved.m4a');
      await Directory(p.dirname(dest)).create();
      final exporter = WindowsSaveDialogExporter(
        pickPath: (name) async {
          suggested = name;
          return dest;
        },
      );
      final r = await exporter.export(
        FileExportSource(source),
        fileName: 'Meeting.m4a',
      );
      expect(suggested, 'Meeting.m4a');
      expect(r.outcome, ExportOutcome.saved);
      expect(r.savedPath, dest);
      expect(await File(dest).readAsBytes(), [9, 8, 7]);
      expect(await File('$dest.part').exists(), isFalse);
      expect(await source.exists(), isTrue, reason: 'source is left alone');
    });

    test('overwrites an existing destination', () async {
      final dest = p.join(tmp.path, 'existing.m4a');
      await File(dest).writeAsBytes([0, 0, 0, 0, 0, 0]);
      final exporter = WindowsSaveDialogExporter(pickPath: (_) async => dest);
      await exporter.export(FileExportSource(source), fileName: 'x.m4a');
      expect(await File(dest).readAsBytes(), [9, 8, 7]);
    });

    test('cancel writes nothing', () async {
      final exporter = WindowsSaveDialogExporter(pickPath: (_) async => null);
      final r = await exporter.export(
        FileExportSource(source),
        fileName: 'x.m4a',
      );
      expect(r.outcome, ExportOutcome.cancelled);
      expect(exportResultMessage(r), isNull);
    });

    test('saving onto the source itself keeps its content', () async {
      final exporter = WindowsSaveDialogExporter(
        pickPath: (_) async => source.path,
      );
      final r = await exporter.export(
        FileExportSource(source),
        fileName: 'src.m4a',
      );
      expect(r.outcome, ExportOutcome.saved);
      expect(await source.readAsBytes(), [9, 8, 7]);
    });

    test('staging dir is deleted on release', () async {
      final exporter = WindowsSaveDialogExporter(pickPath: (_) async => null);
      final dir = await exporter.createStagingDir();
      await File(p.join(dir.path, 'f')).writeAsString('x');
      await exporter.releaseStagingDir(dir);
      expect(await dir.exists(), isFalse);
    });
  });

  test('result messages', () {
    expect(exportResultMessage(const ExportResult.saved(r'C:\a.mp3')),
        r'Saved to C:\a.mp3');
    expect(exportResultMessage(ExportResult.shared), isNull);
  });

  group('saveAsMenuText', () {
    test('hidden when the platform cannot export (iOS)', () {
      expect(
        saveAsMenuText(const UnsupportedAudioExporter(), const Recording(id: 1)),
        isNull,
      );
    });

    test('hidden when the server reports no audio', () {
      expect(
        saveAsMenuText(
          WindowsSaveDialogExporter(pickPath: (_) async => null),
          const Recording(id: 1, audioAvailable: false),
        ),
        isNull,
      );
    });

    test('shown when audio availability is unknown; wording per platform', () {
      final win = saveAsMenuText(
        WindowsSaveDialogExporter(pickPath: (_) async => null),
        const Recording(id: 1),
      )!;
      expect(win.label, 'Save as…');
      expect(win.subtitle, contains('folder'));
      final android = saveAsMenuText(_RecordingExporter(tmp), const Recording(id: 1))!;
      expect(android.subtitle, contains('Share'));
    });
  });
}
