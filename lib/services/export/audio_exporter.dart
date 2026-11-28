// "Save as…" for audio files: hands a file to the user, per platform.
//
// - Android: the system share sheet (issue #16 asks for "export via share
//   sheet"). Implemented in packages/speakr_saf with a hand-rolled,
//   non-exported ContentProvider, so no storage permission and no new
//   dependency. The user picks Drive, Files, a messenger, etc.
// - Windows: the native Save dialog (file_picker, already a dependency —
//   saveFile() without bytes only returns the chosen path), then a copy.
// - Everything else (iOS): unsupported, so the menu entry is hidden. iOS
//   would need a UIActivityViewController bridge we don't have yet, and
//   can't be verified without a Mac.

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:speakr_saf/speakr_saf.dart';

/// What to export.
sealed class ExportSource {
  const ExportSource();
}

/// A plain file on disk.
class FileExportSource extends ExportSource {
  const FileExportSource(this.file);
  final File file;
}

/// An Android Storage Access Framework document (auto-upload folders).
class DocumentExportSource extends ExportSource {
  const DocumentExportSource(this.uri);
  final String uri;
}

enum ExportOutcome {
  /// Written to [ExportResult.savedPath].
  saved,

  /// Handed to the share sheet; what the user does next is unknown.
  shared,

  /// The user closed the dialog without choosing a destination.
  cancelled,
}

class ExportResult {
  const ExportResult._(this.outcome, [this.savedPath]);
  const ExportResult.saved(String path) : this._(ExportOutcome.saved, path);
  static const shared = ExportResult._(ExportOutcome.shared);
  static const cancelled = ExportResult._(ExportOutcome.cancelled);

  final ExportOutcome outcome;
  final String? savedPath;
}

abstract class AudioExporter {
  /// Whether "Save as…" should be offered at all on this platform.
  bool get isSupported;

  /// Whether [export] opens a share sheet (affects labels).
  bool get usesShareSheet;

  /// A fresh, empty directory to download a remote recording into before
  /// [export]. Pass it to [releaseStagingDir] when done.
  Future<Directory> createStagingDir();

  /// Hands [source] to the user, suggesting [fileName].
  Future<ExportResult> export(ExportSource source, {required String fileName});

  /// Cleans up after [createStagingDir]. The share-sheet exporter keeps the
  /// file because the receiving app may still be reading it.
  Future<void> releaseStagingDir(Directory dir);
}

final audioExporterProvider = Provider<AudioExporter>((ref) {
  if (Platform.isAndroid) return AndroidShareExporter();
  if (Platform.isWindows) return WindowsSaveDialogExporter();
  return const UnsupportedAudioExporter();
});

class AndroidShareExporter implements AudioExporter {
  static const _title = 'Save or share recording';

  @override
  bool get isSupported => true;

  @override
  bool get usesShareSheet => true;

  @override
  Future<Directory> createStagingDir() async =>
      Directory(await SpeakrSaf.prepareShareDir());

  @override
  Future<ExportResult> export(
    ExportSource source, {
    required String fileName,
  }) async {
    switch (source) {
      case FileExportSource(:final file):
        // The share target sees the file's own name, so make sure it
        // carries the suggested one (cheap rename inside the staging dir).
        var shared = file;
        if (p.basename(file.path) != fileName) {
          shared = await file.rename(p.join(file.parent.path, fileName));
        }
        await SpeakrSaf.shareFile(shared.path, chooserTitle: _title);
      case DocumentExportSource(:final uri):
        await SpeakrSaf.shareDocument(
          uri,
          name: fileName,
          chooserTitle: _title,
        );
    }
    return ExportResult.shared;
  }

  @override
  Future<void> releaseStagingDir(Directory dir) async {
    // Kept until the next prepareShareDir(); see the plugin.
  }
}

/// Picks a destination path for [suggestedName]; null when cancelled.
typedef SavePathPicker = Future<String?> Function(String suggestedName);

Future<String?> _nativeSaveDialog(String suggestedName) {
  final ext = p.extension(suggestedName).replaceFirst('.', '');
  return FilePicker.saveFile(
    dialogTitle: 'Save recording as',
    fileName: suggestedName,
    type: ext.isEmpty ? FileType.any : FileType.custom,
    allowedExtensions: ext.isEmpty ? null : [ext],
    lockParentWindow: true,
  );
}

class WindowsSaveDialogExporter implements AudioExporter {
  WindowsSaveDialogExporter({SavePathPicker? pickPath})
    : _pickPath = pickPath ?? _nativeSaveDialog;

  final SavePathPicker _pickPath;

  @override
  bool get isSupported => true;

  @override
  bool get usesShareSheet => false;

  @override
  Future<Directory> createStagingDir() =>
      Directory.systemTemp.createTemp('speakr_export_');

  @override
  Future<ExportResult> export(
    ExportSource source, {
    required String fileName,
  }) async {
    final file = switch (source) {
      FileExportSource(:final file) => file,
      DocumentExportSource() => throw UnsupportedError(
        'Document URIs only exist on Android',
      ),
    };
    final dest = await _pickPath(fileName);
    if (dest == null) return ExportResult.cancelled;
    // Saving a pending file onto itself would truncate it.
    if (!p.equals(p.absolute(file.path), p.absolute(dest))) {
      final tmp = File('$dest.part');
      try {
        await file.copy(tmp.path);
        final target = File(dest);
        if (await target.exists()) await target.delete();
        await tmp.rename(dest);
      } catch (_) {
        if (await tmp.exists()) await tmp.delete();
        rethrow;
      }
    }
    return ExportResult.saved(dest);
  }

  @override
  Future<void> releaseStagingDir(Directory dir) async {
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}

class UnsupportedAudioExporter implements AudioExporter {
  const UnsupportedAudioExporter();

  @override
  bool get isSupported => false;

  @override
  bool get usesShareSheet => false;

  @override
  Future<Directory> createStagingDir() => throw UnsupportedError('No export');

  @override
  Future<ExportResult> export(
    ExportSource source, {
    required String fileName,
  }) => throw UnsupportedError('No export');

  @override
  Future<void> releaseStagingDir(Directory dir) async {}
}

// ── File naming ─────────────────────────────────────────────────────────────

const _contentTypeExtensions = {
  'audio/mpeg': '.mp3',
  'audio/mp3': '.mp3',
  'audio/mp4': '.m4a',
  'audio/x-m4a': '.m4a',
  'audio/m4a': '.m4a',
  'audio/aac': '.aac',
  'audio/wav': '.wav',
  'audio/x-wav': '.wav',
  'audio/wave': '.wav',
  'audio/ogg': '.ogg',
  'audio/opus': '.opus',
  'audio/webm': '.webm',
  'audio/flac': '.flac',
  'audio/x-flac': '.flac',
  'audio/amr': '.amr',
  'audio/3gpp': '.3gp',
  'video/mp4': '.mp4',
  'video/webm': '.webm',
};

/// Extension (with dot) for a Content-Type header, or null if unknown.
String? extensionForContentType(String? contentType) {
  if (contentType == null) return null;
  final mime = contentType.split(';').first.trim().toLowerCase();
  return _contentTypeExtensions[mime];
}

/// The filename from a Content-Disposition header (RFC 6266), preferring
/// the RFC 5987 `filename*=` form. Null when absent.
String? filenameFromContentDisposition(String? header) {
  if (header == null) return null;
  final star = RegExp(
    r"""filename\*\s*=\s*([^']*)'[^']*'([^;]+)""",
    caseSensitive: false,
  ).firstMatch(header);
  if (star != null) {
    try {
      return Uri.decodeComponent(star.group(2)!.trim().replaceAll('"', ''));
    } on ArgumentError {
      // Fall through to the plain form.
    }
  }
  final plain = RegExp(
    r'filename\s*=\s*("([^"]*)"|[^;]+)',
    caseSensitive: false,
  ).firstMatch(header);
  if (plain == null) return null;
  final name = (plain.group(2) ?? plain.group(1)!).trim();
  return name.isEmpty ? null : name;
}

/// Makes [raw] safe as a file name on Windows and Android: strips path
/// separators, reserved characters and control characters, trims trailing
/// dots/spaces and caps the length. Returns '' if nothing usable is left.
String sanitizeFileName(String raw) {
  var s = raw
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  s = s.replaceAll(RegExp(r'[. ]+$'), '');
  if (s.length > 120) s = s.substring(0, 120).trimRight();
  return s;
}

/// Suggested file name for a server recording's audio. The base is the
/// title, else the original upload's name, else `recording-<id>`. The
/// extension comes from what the server actually served (it may transcode),
/// falling back to the original upload's extension.
String suggestedRecordingFileName({
  required int id,
  String? title,
  String? originalFilename,
  String? contentType,
  String? contentDisposition,
}) {
  final served = filenameFromContentDisposition(contentDisposition);
  var ext = served == null ? '' : p.extension(served).toLowerCase();
  if (ext.isEmpty) ext = extensionForContentType(contentType) ?? '';
  if (ext.isEmpty && originalFilename != null) {
    ext = p.extension(originalFilename).toLowerCase();
  }

  var base = sanitizeFileName(title ?? '');
  if (base.isEmpty && originalFilename != null) {
    base = sanitizeFileName(p.basenameWithoutExtension(originalFilename));
  }
  if (base.isEmpty) base = 'recording-$id';
  if (ext.isNotEmpty && base.toLowerCase().endsWith(ext)) return base;
  return '$base$ext';
}

/// Snackbar text for a finished export, or null when nothing needs saying
/// (cancelled, or the share sheet is its own feedback).
String? exportResultMessage(ExportResult result) => switch (result.outcome) {
  ExportOutcome.saved => 'Saved to ${result.savedPath}',
  ExportOutcome.shared || ExportOutcome.cancelled => null,
};
