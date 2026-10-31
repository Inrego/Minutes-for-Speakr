import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:win32_registry/win32_registry.dart';

import 'auto_record_settings.dart';
import 'mic_user.dart';

/// Streams the set of apps currently registered as using the default
/// microphone. Polled (default 2 s on Windows). Emits the empty list on
/// unsupported platforms.
abstract class MicMonitor {
  Stream<List<MicUser>> get usersStream;

  /// Last sample. Useful for one-off settings-screen reads without
  /// having to subscribe to the stream.
  List<MicUser> get current;

  Future<void> dispose();
}

MicMonitor createMicMonitor({
  Duration pollInterval = const Duration(seconds: 2),
}) {
  if (Platform.isWindows) {
    return _WindowsMicMonitor(pollInterval: pollInterval);
  }
  return _NoopMicMonitor();
}

// ── Stub for non-Windows ─────────────────────────────────────────────────────

class _NoopMicMonitor implements MicMonitor {
  final _ctrl = StreamController<List<MicUser>>.broadcast();

  @override
  List<MicUser> get current => const [];

  @override
  Stream<List<MicUser>> get usersStream => _ctrl.stream;

  @override
  Future<void> dispose() async => _ctrl.close();
}

// ── Windows: registry poll ──────────────────────────────────────────────────

/// Polls two sources and merges them (see [mergeMicUsers]):
///
/// 1. Live WASAPI capture sessions from the native recorder
///    (`listMicSessions`), which decide "in use right now". Windows 11
///    moved mic usage history into an admin-only database and stopped
///    updating the registry values below, so on current builds the
///    registry alone never sees a meeting start.
/// 2. `HKCU\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\
///    ConsentStore\microphone\` and its `NonPackaged\` subkey. Each leaf
///    has `LastUsedTimeStart` / `LastUsedTimeStop` (FILETIME as
///    `REG_QWORD`); `Start > Stop` means in use. Kept as history and for
///    builds that still update it.
class _WindowsMicMonitor implements MicMonitor {
  _WindowsMicMonitor({required this.pollInterval}) {
    _timer = Timer.periodic(pollInterval, (_) => _tick());
    // Fire one immediate tick so the settings screen has a value before
    // the first interval elapses.
    Future<void>.microtask(_tick);
  }

  final Duration pollInterval;
  final _ctrl = StreamController<List<MicUser>>.broadcast();
  Timer? _timer;
  List<MicUser> _last = const [];
  bool _running = false;

  static const _channel = MethodChannel('speakr.audio/recorder');

  /// When each live session identity was first seen, so its `lastStart`
  /// stays stable across polls. Keyed by [micUserId].
  final Map<String, DateTime> _activeSince = {};

  static const _rootPath = r'Software\Microsoft\Windows\CurrentVersion'
      r'\CapabilityAccessManager\ConsentStore\microphone';

  @override
  List<MicUser> get current => _last;

  @override
  Stream<List<MicUser>> get usersStream => _ctrl.stream;

  @override
  Future<void> dispose() async {
    _timer?.cancel();
    await _ctrl.close();
  }

  Future<void> _tick() async {
    if (_running) return;
    _running = true;
    try {
      final sessions = await _readSessions();
      final list = mergeMicUsers(
        registry: _readAll(),
        sessions: sessions,
        activeSince: _activeSince,
        now: DateTime.now(),
      );
      _last = list;
      _ctrl.add(list);
    } catch (e, st) {
      debugPrint('[mic-monitor] poll failed: $e\n$st');
    } finally {
      _running = false;
    }
  }

  Future<List<MicSession>> _readSessions() async {
    try {
      final r = await _channel
          .invokeListMethod<Map<Object?, Object?>>('listMicSessions');
      return [for (final m in r ?? const []) MicSession.fromChannel(m)];
    } on MissingPluginException {
      return const [];
    } on PlatformException catch (e) {
      debugPrint('[mic-monitor] listMicSessions failed: $e');
      return const [];
    }
  }

  List<MicUser> _readAll() {
    final out = <MicUser>[];
    RegistryKey? root;
    try {
      root = Registry.openPath(
        RegistryHive.currentUser,
        path: _rootPath,
        desiredAccessRights: AccessRights.readOnly,
      );
    } catch (_) {
      return out;
    }
    try {
      for (final subName in root.subkeyNames) {
        if (subName.toLowerCase() == 'nonpackaged') {
          _readNonPackaged(root, out);
        } else {
          _readPackaged(root, subName, out);
        }
      }
    } finally {
      root.close();
    }
    return out;
  }

  void _readPackaged(RegistryKey root, String subName, List<MicUser> out) {
    RegistryKey? key;
    try {
      key = Registry.openPath(
        RegistryHive.currentUser,
        path: '$_rootPath\\$subName',
        desiredAccessRights: AccessRights.readOnly,
      );
    } catch (_) {
      return;
    }
    try {
      final start = _readFiletime(key, 'LastUsedTimeStart');
      final stop = _readFiletime(key, 'LastUsedTimeStop');
      if (start == null && stop == null) return;
      out.add(MicUser(
        key: subName,
        displayName: _packageDisplayName(subName),
        kind: AllowlistKind.packagedPrefix,
        lastStart: start ?? DateTime.fromMillisecondsSinceEpoch(0),
        lastStop: stop ?? DateTime.fromMillisecondsSinceEpoch(0),
      ));
    } finally {
      key.close();
    }
  }

  void _readNonPackaged(RegistryKey root, List<MicUser> out) {
    RegistryKey? np;
    try {
      np = Registry.openPath(
        RegistryHive.currentUser,
        path: '$_rootPath\\NonPackaged',
        desiredAccessRights: AccessRights.readOnly,
      );
    } catch (_) {
      return;
    }
    try {
      for (final subName in np.subkeyNames) {
        RegistryKey? key;
        try {
          key = Registry.openPath(
            RegistryHive.currentUser,
            path: '$_rootPath\\NonPackaged\\$subName',
            desiredAccessRights: AccessRights.readOnly,
          );
        } catch (_) {
          continue;
        }
        try {
          final start = _readFiletime(key, 'LastUsedTimeStart');
          final stop = _readFiletime(key, 'LastUsedTimeStop');
          if (start == null && stop == null) continue;
          // Subkey name is `C:#Program Files#...#Teams.exe`.
          final exePath = subName.replaceAll('#', '\\');
          final basename = _basename(exePath);
          out.add(MicUser(
            key: basename,
            displayName: basename,
            kind: AllowlistKind.exeBasename,
            exePath: exePath,
            lastStart: start ?? DateTime.fromMillisecondsSinceEpoch(0),
            lastStop: stop ?? DateTime.fromMillisecondsSinceEpoch(0),
          ));
        } finally {
          key.close();
        }
      }
    } finally {
      np.close();
    }
  }

  /// Reads a 64-bit FILETIME registry value (REG_QWORD) and converts to
  /// a Dart [DateTime]. FILETIME = 100-ns ticks since 1601-01-01 UTC.
  DateTime? _readFiletime(RegistryKey key, String name) {
    try {
      final v = key.getIntValue(name);
      if (v == null || v == 0) return null;
      return _filetimeToDateTime(v);
    } catch (_) {
      return null;
    }
  }

  static DateTime _filetimeToDateTime(int filetime) {
    // 11644473600000 ms between 1601-01-01 and 1970-01-01.
    final ms = (filetime ~/ 10000) - 11644473600000;
    if (ms < 0) return DateTime.fromMillisecondsSinceEpoch(0);
    return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toLocal();
  }

}

String _basename(String path) {
  final i = path.lastIndexOf('\\');
  return i < 0 ? path : path.substring(i + 1);
}

String _packageDisplayName(String packageFamily) {
  // Strip the publisher hash: `MSTeams_8wekyb3d8bbwe` → `MSTeams`.
  final i = packageFamily.indexOf('_');
  return i < 0 ? packageFamily : packageFamily.substring(0, i);
}

// ── Live sessions ────────────────────────────────────────────────────────────

/// A process with an active capture session on some microphone, as
/// reported by the native recorder.
@immutable
class MicSession {
  const MicSession({
    required this.exePath,
    this.packageFamily = '',
    this.hostExePath = '',
  });

  factory MicSession.fromChannel(Map<Object?, Object?> m) => MicSession(
        exePath: m['exePath'] as String? ?? '',
        packageFamily: m['packageFamily'] as String? ?? '',
        hostExePath: m['hostExePath'] as String? ?? '',
      );

  final String exePath;

  /// Package family of the process or its nearest packaged ancestor
  /// (the new Teams captures in an unpackaged WebView2 child). Empty
  /// when there is none.
  final String packageFamily;

  /// For an unpackaged `msedgewebview2.exe`, the exe hosting it.
  final String hostExePath;
}

/// Identity used to merge registry and session entries.
String micUserId(AllowlistKind kind, String key) =>
    '${kind.name}:${key.toLowerCase()}';

/// The registry entries, with every identity that has a live capture
/// session marked in use (and added when the registry doesn't know it).
/// [activeSince] remembers when each live identity was first seen so
/// `lastStart` stays stable across polls; identities whose session
/// ended are dropped from it.
@visibleForTesting
List<MicUser> mergeMicUsers({
  required List<MicUser> registry,
  required List<MicSession> sessions,
  required Map<String, DateTime> activeSince,
  required DateTime now,
}) {
  final live = <String, MicUser>{};
  void add(AllowlistKind kind, String key, String displayName,
      String? exePath) {
    if (key.isEmpty) return;
    final id = micUserId(kind, key);
    if (live.containsKey(id)) return;
    live[id] = MicUser(
      key: key,
      displayName: displayName,
      kind: kind,
      exePath: exePath,
      lastStart: activeSince[id] ??= now,
      lastStop: DateTime.fromMillisecondsSinceEpoch(0),
    );
  }

  for (final s in sessions) {
    if (s.packageFamily.isNotEmpty) {
      add(AllowlistKind.packagedPrefix, s.packageFamily,
          _packageDisplayName(s.packageFamily), null);
      continue;
    }
    for (final path in [s.exePath, s.hostExePath]) {
      if (path.isEmpty) continue;
      final base = _basename(path);
      add(AllowlistKind.exeBasename, base, base, path);
    }
  }
  activeSince.removeWhere((id, _) => !live.containsKey(id));

  final out = <MicUser>[
    for (final r in registry) live.remove(micUserId(r.kind, r.key)) ?? r,
  ];
  out.addAll(live.values);
  return out;
}
