import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:speakr_app/features/live/session_file.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('session_file_test');
  });

  tearDown(() async {
    await dir.delete(recursive: true);
  });

  Future<String> writeFile(String name, List<int> bytes) async {
    final f = File('${dir.path}${Platform.pathSeparator}$name');
    await f.writeAsBytes(bytes);
    return f.path;
  }

  test('retrying Save after a failed upload reuses the finished file '
      'without stopping the recorder again (issue #16)', () async {
    final path = await writeFile('speakr_1.m4a', [1, 2, 3]);
    final session = SessionFile()..begin(path);
    var stops = 0;
    // The native recorders answer every stop after the first with null.
    Future<String?> stop() async => stops++ == 0 ? path : null;

    expect(await session.finish(stop), path);
    // First upload fails; the user taps Save again.
    expect(await session.finish(stop), path);
    expect(stops, 1);
  });

  test('falls back to the started file when the recorder reports no path',
      () async {
    final path = await writeFile('speakr_2.m4a', [1, 2, 3]);
    final session = SessionFile()..begin(path);

    expect(await session.finish(() async => null), path);
    expect(session.finishedPath, path);
  });

  test('returns null when the recorder reports no path and the file is gone',
      () async {
    // The recorders delete the file when the encoder fails.
    final session = SessionFile()
      ..begin('${dir.path}${Platform.pathSeparator}missing.m4a');

    expect(await session.finish(() async => null), isNull);
  });

  test('ignores an empty started file', () async {
    final path = await writeFile('speakr_3.m4a', const []);
    final session = SessionFile()..begin(path);

    expect(await session.finish(() async => null), isNull);
  });

  test('a new session stops its own recorder', () async {
    final first = await writeFile('speakr_4.m4a', [1]);
    final second = await writeFile('speakr_5.m4a', [2]);
    final session = SessionFile()..begin(first);
    await session.finish(() async => first);

    session.begin(second);
    var stopped = false;
    expect(
      await session.finish(() async {
        stopped = true;
        return second;
      }),
      second,
    );
    expect(stopped, isTrue);
  });

  test('clear forgets the finished file', () async {
    final path = await writeFile('speakr_6.m4a', [1]);
    final session = SessionFile()..begin(path);
    await session.finish(() async => path);

    session.clear();
    expect(session.finishedPath, isNull);
    expect(await session.finish(() async => null), isNull);
  });

  test('hasStartedFile tells whether the recorder kept a non-empty file',
      () async {
    final session = SessionFile();
    expect(session.hasStartedFile, isFalse);

    session.begin(await writeFile('speakr_5.m4a', [1, 2, 3]));
    expect(session.hasStartedFile, isTrue);

    session.begin(await writeFile('speakr_6.m4a', const []));
    expect(session.hasStartedFile, isFalse);

    session.begin('${dir.path}${Platform.pathSeparator}gone.m4a');
    expect(session.hasStartedFile, isFalse);
  });

  test('stop after a mid-session error returns the kept partial file',
      () async {
    // Windows' recorder used to delete the partial file on a mid-session
    // error and answer stop with an error; it now finalizes the file and
    // returns its path, so Save uploads what was captured (issue #16).
    final path = await writeFile('speakr_7.m4a', [1, 2, 3]);
    final session = SessionFile()..begin(path);
    expect(session.hasStartedFile, isTrue);
    expect(await session.finish(() async => path), path);
  });
}
