import 'package:flutter_test/flutter_test.dart';
import 'package:speakr_app/services/auto_record/auto_record_settings.dart';
import 'package:speakr_app/services/auto_record/mic_monitor.dart';
import 'package:speakr_app/services/auto_record/mic_user.dart';

void main() {
  final t0 = DateTime(2026, 10, 31, 12);
  final staleTeams = MicUser(
    key: 'MSTeams_8wekyb3d8bbwe',
    displayName: 'MSTeams',
    kind: AllowlistKind.packagedPrefix,
    lastStart: DateTime(2026, 10, 22, 11, 15),
    lastStop: DateTime(2026, 10, 22, 11, 27),
  );

  test('a live session marks a stale registry entry in use', () {
    final out = mergeMicUsers(
      registry: [staleTeams],
      sessions: const [
        MicSession(
          exePath: r'C:\Program Files (x86)\Microsoft\EdgeWebView\msedgewebview2.exe',
          packageFamily: 'MSTeams_8wekyb3d8bbwe',
        ),
      ],
      activeSince: {},
      now: t0,
    );
    expect(out, hasLength(1));
    expect(out.single.isInUse, isTrue);
    expect(out.single.lastStart, t0);
    expect(
      out.single.matches(const AllowlistEntry(
        key: 'MSTeams_8wekyb3d8bbwe',
        displayName: 'MSTeams',
        kind: AllowlistKind.packagedPrefix,
      )),
      isTrue,
    );
  });

  test('unpackaged sessions report the exe and the WebView2 host', () {
    final out = mergeMicUsers(
      registry: const [],
      sessions: const [
        MicSession(
          exePath: r'C:\x\msedgewebview2.exe',
          hostExePath: r'C:\Apps\Zoom.exe',
        ),
      ],
      activeSince: {},
      now: t0,
    );
    expect(out.map((u) => u.key), ['msedgewebview2.exe', 'Zoom.exe']);
    expect(out.every((u) => u.isInUse), isTrue);
    expect(out.last.exePath, r'C:\Apps\Zoom.exe');
  });

  test('lastStart stays at first sighting and resets after the session ends',
      () {
    final since = <String, DateTime>{};
    const s = [MicSession(exePath: r'C:\Apps\Zoom.exe')];
    mergeMicUsers(registry: const [], sessions: s, activeSince: since, now: t0);
    final later = mergeMicUsers(
      registry: const [],
      sessions: s,
      activeSince: since,
      now: t0.add(const Duration(seconds: 4)),
    );
    expect(later.single.lastStart, t0);

    final ended = mergeMicUsers(
      registry: const [],
      sessions: const [],
      activeSince: since,
      now: t0.add(const Duration(seconds: 6)),
    );
    expect(ended, isEmpty);
    expect(since, isEmpty);
  });

  test('registry entries without a session pass through unchanged', () {
    final out = mergeMicUsers(
      registry: [staleTeams],
      sessions: const [],
      activeSince: {},
      now: t0,
    );
    expect(identical(out.single, staleTeams), isTrue);
    expect(out.single.isInUse, isFalse);
  });
}
