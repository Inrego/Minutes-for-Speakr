import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:speakr_app/features/live/recorder_health.dart';

Future<RecorderProbeResult> Function() _probe({
  bool recording = true,
  String? error,
}) =>
    () async => (recording: recording, error: error);

void main() {
  group('RecorderHealth', () {
    late RecorderHealth health;

    setUp(() {
      health = RecorderHealth()..begin();
    });

    test('a recorder that keeps running stays healthy', () async {
      for (var i = 0; i < 5; i++) {
        expect(await health.check(_probe()), isNull);
      }
      expect(health.failure, isNull);
    });

    test('one missed probe is not a failure', () async {
      expect(await health.check(_probe(recording: false)), isNull);
      expect(await health.check(_probe()), isNull);
      // The miss was reset by the healthy probe, so one more is fine.
      expect(await health.check(_probe(recording: false)), isNull);
      expect(health.failure, isNull);
    });

    test('consecutive misses report the recorder as stopped once', () async {
      expect(await health.check(_probe(recording: false)), isNull);
      expect(await health.check(_probe(recording: false)),
          RecorderHealth.stoppedMessage);
      expect(health.failure, RecorderHealth.stoppedMessage);
      // Already reported: later probes don't fire again.
      var probed = false;
      expect(
        await health.check(() async {
          probed = true;
          return (recording: false, error: null);
        }),
        isNull,
      );
      expect(probed, isFalse);
    });

    test('a native error fails the session at once', () async {
      expect(
        await health.check(_probe(error: 'The microphone stopped (error -6).')),
        'The microphone stopped (error -6).',
      );
    });

    test('a blank native error is ignored', () async {
      expect(await health.check(_probe(error: '  ')), isNull);
      expect(health.failure, isNull);
    });

    test('a probe that throws counts as a miss', () async {
      Future<RecorderProbeResult> boom() async => throw Exception('channel');
      expect(await health.check(boom), isNull);
      expect(await health.check(boom), RecorderHealth.stoppedMessage);
    });

    test('does not probe before a session begins', () async {
      final idle = RecorderHealth();
      var probed = false;
      expect(
        await idle.check(() async {
          probed = true;
          return (recording: false, error: null);
        }),
        isNull,
      );
      expect(probed, isFalse);
    });

    test('a probe answering after Save ended the session is ignored',
        () async {
      health = RecorderHealth(missesBeforeFailure: 1)..begin();
      final answer = Completer<RecorderProbeResult>();
      final pending = health.check(() => answer.future);
      // Save stops the recorder on purpose, then the probe sees it stopped.
      health.end();
      answer.complete((recording: false, error: null));
      expect(await pending, isNull);
      expect(health.failure, isNull);
    });

    test('a stale probe from the previous session is ignored', () async {
      health = RecorderHealth(missesBeforeFailure: 1)..begin();
      final stale = Completer<RecorderProbeResult>();
      final pending = health.check(() => stale.future);
      health
        ..end()
        ..begin();
      // The new session can probe while the old probe is still hanging.
      expect(await health.check(_probe()), isNull);
      stale.complete((recording: false, error: 'old session'));
      expect(await pending, isNull);
      expect(health.failure, isNull);
    });

    test('overlapping probes in one session run only once', () async {
      final answer = Completer<RecorderProbeResult>();
      var calls = 0;
      Future<RecorderProbeResult> slow() {
        calls++;
        return answer.future;
      }

      final first = health.check(slow);
      expect(await health.check(slow), isNull);
      answer.complete((recording: true, error: null));
      expect(await first, isNull);
      expect(calls, 1);
    });

    test('a new session clears the previous failure', () async {
      await health.check(_probe(error: 'dead'));
      expect(health.failure, 'dead');
      health.begin();
      expect(health.failure, isNull);
      expect(await health.check(_probe()), isNull);
    });
  });

  group('failureMessage', () {
    test('points at Save when the recorder kept the captured audio', () {
      final m = RecorderHealth.failureMessage('WriteSample failed.',
          captureSaved: true);
      expect(m, startsWith('WriteSample failed. '));
      expect(m, contains('Tap Save to upload what was captured.'));
    });

    test('does not promise Save when the file could not be kept', () {
      final m = RecorderHealth.failureMessage('Sink writer finalize failed',
          captureSaved: false);
      expect(m, startsWith('Sink writer finalize failed. '));
      expect(m, isNot(contains('Save')));
      expect(m, contains('could not be saved'));
    });
  });
}
