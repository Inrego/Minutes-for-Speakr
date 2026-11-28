import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:speakr_app/features/live/live_controller.dart';
import 'package:speakr_app/features/live/recording_state.dart';
import 'package:speakr_app/services/audio/live_audio_recorder.dart';
import 'package:speakr_app/services/audio/native_live_audio_recorder.dart';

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
}
