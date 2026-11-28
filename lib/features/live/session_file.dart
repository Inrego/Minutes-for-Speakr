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
  /// already finalized) or when the encoder failed (they delete the file
  /// then), so a file that still exists is the finished recording.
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

  Future<String?> _existingStartedFile() async {
    final path = _startedPath;
    if (path == null) return null;
    try {
      final file = File(path);
      if (await file.exists() && await file.length() > 0) return path;
    } catch (_) {}
    return null;
  }
}
