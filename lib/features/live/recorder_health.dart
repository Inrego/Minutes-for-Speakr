/// One reading of the native recorder during a live session.
///
/// [recording] is the recorder's `isRecording` answer. [error] is a
/// reason the recorder reported for no longer capturing (worker exited,
/// mic reads failing), or null.
typedef RecorderProbeResult = ({bool recording, String? error});

/// Decides, from periodic probes, whether a live session has lost its
/// recorder.
///
/// Issue #16: the native recorder could stop mid-session (worker gone,
/// activity recreated with a fresh recorder) while the live screen kept
/// ticking, and the user only found out at Save, after the meeting. The
/// controller probes the recorder every few seconds and reports a
/// failure from here, so the screen can say so while it still matters.
///
/// Only the recorder's own state counts. Silence, a level of 0, or a
/// paused session are not failures: the native recorders keep answering
/// `isRecording` true while paused.
class RecorderHealth {
  RecorderHealth({this.missesBeforeFailure = 2});

  /// How many probes in a row must find the recorder not running before
  /// the session counts as failed. One miss can be a probe racing a
  /// state change or a channel hiccup (`isRecording` answers false on a
  /// channel error), so it takes more than one.
  final int missesBeforeFailure;

  /// Message shown when the recorder stopped without giving a reason.
  static const stoppedMessage = 'The recorder stopped unexpectedly.';

  /// The text shown when the session failed for [reason]. Save is only
  /// offered when [captureSaved]: the recorder left a non-empty file
  /// behind. Both native recorders keep the audio captured up to a
  /// mid-session error, but if it could not be finalized the file is
  /// gone and Save would fail.
  static String failureMessage(String reason, {required bool captureSaved}) {
    final trimmed = reason.trim();
    final sentence =
        RegExp(r'[.!?]$').hasMatch(trimmed) ? trimmed : '$trimmed.';
    return captureSaved
        ? '$sentence Nothing more is being recorded. Tap Save to upload '
            'what was captured.'
        : '$sentence Nothing more is being recorded, and the audio captured '
            'so far could not be saved. Tap Discard to close the session.';
  }

  int _session = 0;
  bool _active = false;
  int? _probingSession;
  int _misses = 0;
  String? _failure;

  /// The reason the current session failed, or null while healthy.
  String? get failure => _failure;

  /// Whether probes are being accepted (between [begin] and [end]).
  bool get active => _active;

  /// The recorder started writing a new session.
  void begin() {
    _session++;
    _active = true;
    _misses = 0;
    _failure = null;
  }

  /// The session ended on purpose (Save, discard, reset). Results of
  /// probes still in flight are ignored, since Save stops the recorder
  /// and a probe answering "not recording" then is expected.
  void end() {
    _session++;
    _active = false;
    _misses = 0;
  }

  /// Runs [probe] and returns the failure reason the first time the
  /// session is judged dead, null otherwise. Does nothing while
  /// inactive, already failed, or while a probe for this session is
  /// still in flight. A probe that throws counts as a miss.
  Future<String?> check(Future<RecorderProbeResult> Function() probe) async {
    if (!_active || _failure != null) return null;
    final session = _session;
    if (_probingSession == session) return null;
    _probingSession = session;
    RecorderProbeResult? result;
    try {
      result = await probe();
    } catch (_) {
      result = null;
    } finally {
      if (_probingSession == session) _probingSession = null;
    }
    if (session != _session || !_active || _failure != null) return null;
    return _record(result);
  }

  String? _record(RecorderProbeResult? result) {
    final error = result?.error?.trim();
    if (error != null && error.isNotEmpty) return _failure = error;
    if (result != null && result.recording) {
      _misses = 0;
      return null;
    }
    if (++_misses < missesBeforeFailure) return null;
    return _failure = stoppedMessage;
  }
}
