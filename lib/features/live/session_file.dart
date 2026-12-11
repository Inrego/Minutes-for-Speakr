import 'dart:io';

/// Tracks the output file of one live-recording session through Save.
///
/// Save stops the recorder, then uploads. If the upload fails (a slow
/// uplink timing out on a long recording, a dropped VPN), the session
/// stays on screen so the user can retry. The recorder is already stopped
/// by then, and the native recorders answer a second `stop` with null, so
/// a retry used to fail with "Recorder returned no file path." and leave
/// the finished file orphaned in the cache (issue #16). [finish] stops
/// the recorder once and hands back the same file on every later call.
class SessionFile {
  String? _startedPath;
  String? _finishedPath;

  /// The finalized file, once [finish] has produced one.
  String? get finishedPath => _finishedPath;

  /// Call when the recorder has started writing to [path].
  void begin(String path) {
    _startedPath = path;
    _finishedPath = null;
  }

  /// Stops the recorder through [stopRecorder] the first time and returns
  /// the finished file; later calls return that file without stopping
  /// again. Returns null when there is no usable file.
  ///
  /// When the recorder reports no path, falls back to the path the session
  /// started with if a non-empty file is there. Both native recorders
  /// return null only when they were no longer running (the file is
  /// already finalized) or when the encoder could not finalize anything
  /// (they delete the file then), so a file that still exists is the
  /// finished recording. A mid-session error alone does not lose the
  /// file: the recorders finalize and keep what was captured.
  Future<String?> finish(Future<String?> Function() stopRecorder) async {
    final done = _finishedPath;
    if (done != null) return done;
    final reported = await stopRecorder();
    _finishedPath = reported ?? await _existingStartedFile();
    return _finishedPath;
  }

  /// Forget the session (after upload, discard or reset).
  void clear() {
    _startedPath = null;
    _finishedPath = null;
  }

  /// Whether the file the session started with exists and is non-empty.
  /// After the recorder failed mid-session, this tells whether it kept
  /// the audio captured so far (Save works) or deleted it.
  bool get hasStartedFile {
    final path = _startedPath;
    if (path == null) return false;
    try {
      final file = File(path);
      return file.existsSync() && file.lengthSync() > 0;
    } catch (_) {
      return false;
    }
  }

  Future<String?> _existingStartedFile() async =>
      hasStartedFile ? _startedPath : null;
}
