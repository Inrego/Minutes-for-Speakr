import 'dart:io';

import 'package:path/path.dart' as p;

import '../../api/models.dart';
import '../../api/speakr_api.dart';
import 'audio_exporter.dart';

/// Downloads a server recording's audio into a staging directory, names it
/// from the response headers, and hands it to [exporter].
///
/// The download comes first because the server may transcode on upload, so
/// only the response tells us the real extension. [onDownloaded] fires
/// between the download and the dialog/share sheet so the caller can drop
/// its progress UI.
Future<ExportResult> exportRemoteRecording({
  required SpeakrApi api,
  required AudioExporter exporter,
  required Recording recording,
  void Function(int received, int total)? onProgress,
  void Function()? onDownloaded,
}) async {
  final dir = await exporter.createStagingDir();
  try {
    final partPath = p.join(dir.path, 'download.part');
    final info = await api.downloadAudio(
      recording.id,
      partPath,
      onProgress: onProgress,
    );
    final name = suggestedRecordingFileName(
      id: recording.id,
      title: recording.title,
      originalFilename: recording.originalFilename,
      contentType: info.contentType,
      contentDisposition: info.contentDisposition,
    );
    onDownloaded?.call();
    final source = FileExportSource(
      await File(partPath).rename(p.join(dir.path, name)),
    );
    return await exporter.export(source, fileName: name);
  } finally {
    await exporter.releaseStagingDir(dir);
  }
}
