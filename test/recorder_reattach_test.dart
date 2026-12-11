import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:speakr_app/api/models.dart';
import 'package:speakr_app/features/library/library_controller.dart';
import 'package:speakr_app/features/live/live_controller.dart';
import 'package:speakr_app/features/live/recording_state.dart';
import 'package:speakr_app/services/audio/live_audio_recorder.dart';
import 'package:speakr_app/services/audio/live_audio_recorder_factory.dart';
import 'package:speakr_app/services/audio/native_live_audio_recorder.dart';
import 'package:speakr_app/services/recordings/live_recording_files.dart';

// Issue #16, fix 4: the Android recorder outlives the Activity, so a fresh
// Flutter engine can attach while a native session is still running. It
// must see that session and adopt it, or the file is orphaned.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('speakr.audio/recorder');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  void mockChannel(Object? Function(MethodCall call) handler) {
    messenger.setMockMethodCallHandler(channel, (call) async => handler(call));
  }

  group('ActiveRecorderSession.fromChannel', () {
    test('parses a running session', () {
      final s = ActiveRecorderSession.fromChannel({
        'path': '/cache/speakr_1.m4a',
        'startedAtMs': 1700000000000,
        'elapsedMs': 4025500,
        'paused': true,
        'micEnabled': true,
        'systemEnabled': false,
      })!;
      expect(s.path, '/cache/speakr_1.m4a');
      expect(s.startedAt, DateTime.fromMillisecondsSinceEpoch(1700000000000));
      expect(s.elapsed, const Duration(milliseconds: 4025500));
      expect(s.paused, isTrue);
      expect(s.micEnabled, isTrue);
      expect(s.systemEnabled, isFalse);
    });

    test('null or pathless replies mean no session', () {
      expect(ActiveRecorderSession.fromChannel(null), isNull);
      expect(ActiveRecorderSession.fromChannel({'path': ''}), isNull);
      expect(ActiveRecorderSession.fromChannel({'elapsedMs': 5}), isNull);
    });

    test('tolerates missing optional fields', () {
      final s = ActiveRecorderSession.fromChannel({'path': '/x.m4a'})!;
      expect(s.startedAt, isNull);
      expect(s.elapsed, Duration.zero);
      expect(s.paused, isFalse);
      expect(s.micEnabled, isTrue);
    });
  });

  group('NativeLiveAudioRecorder over the channel', () {
    test('activeSession reports the running native session', () async {
      mockChannel((call) => switch (call.method) {
            'activeSession' => {
                'path': '/cache/speakr_2.m4a',
                'elapsedMs': 61000,
              },
            _ => false,
          });
      final rec = await NativeLiveAudioRecorder.probe();
      final s = await rec.activeSession();
      expect(s?.path, '/cache/speakr_2.m4a');
      expect(s?.elapsed.inSeconds, 61);
    });

    test('activeSession is null when idle or unimplemented', () async {
      mockChannel((call) => null);
      final rec = await NativeLiveAudioRecorder.probe();
      expect(await rec.activeSession(), isNull);

      // Windows has no `activeSession` handler.
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'activeSession') {
          throw MissingPluginException();
        }
        return false;
      });
      expect(await rec.activeSession(), isNull);
    });

    test('stop after reattaching returns the session file', () async {
      mockChannel((call) => switch (call.method) {
            'stop' => '/cache/speakr_3.m4a',
            _ => false,
          });
      final rec = await NativeLiveAudioRecorder.probe();
      expect(await rec.stop(), '/cache/speakr_3.m4a');
    });
  });

  test('adoptedRecordingState shows the running session', () {
    const session = ActiveRecorderSession(
      path: '/cache/speakr_4.m4a',
      startedAt: null,
      elapsed: Duration(minutes: 67, seconds: 5),
      paused: false,
      micEnabled: true,
      systemEnabled: true,
    );
    final s = adoptedRecordingState(const RecordingState(speakers: 3), session);
    expect(s.started, isTrue);
    expect(s.uploading, isFalse);
    expect(s.formattedElapsed, '1:07:05');
    expect(s.paused, isFalse);
    expect(s.micEnabled, isTrue);
    expect(s.systemMode, SystemAudioMode.allSystem);
    // Session settings the recorder doesn't know about are kept.
    expect(s.speakers, 3);
  });
  group('RecordingController adoption', () {
    // The controller builds the `record` plugin fallback synchronously.
    const recordPlugin = MethodChannel('com.llfbandit.record/messages');
    setUp(() {
      messenger.setMockMethodCallHandler(recordPlugin, (call) async => null);
      // Use the native recorder on every host OS, as Android does.
      LiveAudioRecorderFactory.debugCreateAsyncOverride =
          NativeLiveAudioRecorder.probe;
    });
    tearDown(() {
      messenger.setMockMethodCallHandler(recordPlugin, null);
      LiveAudioRecorderFactory.debugCreateAsyncOverride = null;
    });

    ProviderContainer makeContainer() {
      final c = ProviderContainer(overrides: [
        tagsProvider.overrideWith((_) async => const <Tag>[]),
        foldersProvider.overrideWith((_) async => const <Folder>[]),
      ]);
      addTearDown(c.dispose);
      return c;
    }

    test('adopts a running native session and hides its file from recovery',
        () async {
      mockChannel((call) => switch (call.method) {
            'activeSession' => {
                'path': '/files/recordings/speakr_5.m4a',
                'elapsedMs': 90000,
              },
            'getLevel' => 0.0,
            _ => false,
          });
      final c = makeContainer();
      await c.read(recordingControllerProvider.notifier).recorderReady;
      final s = c.read(recordingControllerProvider);
      expect(s.started, isTrue);
      expect(s.elapsedSeconds, 90);
      expect(c.read(liveSessionPathProvider), '/files/recordings/speakr_5.m4a');
    });

    testWidgets('an adopted session is health-checked', (tester) async {
      String? fault;
      mockChannel((call) => switch (call.method) {
            'activeSession' => {'path': '/files/recordings/speakr_7.m4a'},
            'isRecording' => true,
            'getError' => fault,
            'getLevel' => 0.0,
            _ => false,
          });
      final c = makeContainer();
      await c.read(recordingControllerProvider.notifier).recorderReady;
      expect(c.read(recordingControllerProvider).started, isTrue);
      await tester.pump(const Duration(seconds: 4));
      expect(c.read(recordingControllerProvider).recorderFailed, isFalse);
      fault = 'The microphone stopped delivering audio (error -6).';
      await tester.pump(const Duration(seconds: 4));
      final s = c.read(recordingControllerProvider);
      expect(s.recorderFailed, isTrue);
      expect(s.error, contains('microphone stopped'));
      c.dispose();
    });

    // A mid-session error keeps the captured audio on disk; only then
    // may the screen point at Save. Without a file, Save would fail.
    for (final kept in [true, false]) {
      testWidgets(
          'a failed session ${kept ? 'offers' : 'does not offer'} Save '
          'when the partial file is ${kept ? 'kept' : 'gone'}',
          (tester) async {
        final dir = Directory.systemTemp.createTempSync('reattach_test');
        addTearDown(() => dir.deleteSync(recursive: true));
        final path = '${dir.path}${Platform.pathSeparator}speakr_8.m4a';
        if (kept) File(path).writeAsBytesSync([1, 2, 3]);
        mockChannel((call) => switch (call.method) {
              'activeSession' => {'path': path},
              'isRecording' => true,
              'getError' => 'WriteSample failed.',
              'getLevel' => 0.0,
              _ => false,
            });
        final c = makeContainer();
        await c.read(recordingControllerProvider.notifier).recorderReady;
        await tester.pump(const Duration(seconds: 4));
        final s = c.read(recordingControllerProvider);
        expect(s.recorderFailed, isTrue);
        if (kept) {
          expect(s.error, contains('Tap Save'));
        } else {
          expect(s.error, isNot(contains('Save')));
          expect(s.error, contains('could not be saved'));
        }
        c.dispose();
      });
    }

    test('start adopts a running session instead of starting another',
        () async {
      var session = false;
      final calls = <String>[];
      mockChannel((call) {
        calls.add(call.method);
        return switch (call.method) {
          'activeSession' =>
            session ? {'path': '/files/recordings/speakr_6.m4a'} : null,
          'getLevel' => 0.0,
          _ => false,
        };
      });
      final c = makeContainer();
      final controller = c.read(recordingControllerProvider.notifier);
      await controller.recorderReady;
      expect(c.read(recordingControllerProvider).started, isFalse);
      // Another engine's session shows up after the probe.
      session = true;
      await controller.start();
      expect(c.read(recordingControllerProvider).started, isTrue);
      expect(c.read(liveSessionPathProvider), '/files/recordings/speakr_6.m4a');
      expect(calls, isNot(contains('start')));
      expect(calls, isNot(contains('stop')));
    });
  });
}
