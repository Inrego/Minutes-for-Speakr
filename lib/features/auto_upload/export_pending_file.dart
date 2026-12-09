import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/export/audio_exporter.dart';
import 'auto_upload_files.dart';

/// "Save as…" for a not-yet-uploaded file in a watched folder. Leaves the
/// source untouched, so it stays queued for upload.
Future<void> savePendingFileAs(
  BuildContext context,
  AutoUploadFile file,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final exporter = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(audioExporterProvider);
  try {
    final result = await exporter.export(
      file.exportSource,
      fileName: file.name,
    );
    final msg = exportResultMessage(result);
    if (msg != null) messenger.showSnackBar(SnackBar(content: Text(msg)));
  } catch (e) {
    messenger.showSnackBar(
      SnackBar(content: Text('Could not save ${file.name}: $e')),
    );
  }
}
