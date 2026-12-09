import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/models.dart';
import '../../api/providers.dart';
import '../../api/speakr_api.dart';
import '../../services/export/audio_exporter.dart';
import '../../services/export/recording_export.dart';
import '../../theme/colors.dart';
import '../../theme/typography.dart';
import '../library/library_controller.dart';
import 'detail_controller.dart';
import 'reprocess_transcription_dialog.dart';

enum ReprocessKind { transcription, summary }

Future<void> toggleRecordingField(
  BuildContext context,
  WidgetRef ref, {
  required int recordingId,
  required Map<String, dynamic> patch,
  required String successMessage,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final container = ProviderScope.containerOf(context, listen: false);
  final api = container.read(speakrApiProvider);
  try {
    await api.updateRecording(recordingId, patch);
    container.invalidate(recordingDetailProvider(recordingId));
    messenger.showSnackBar(SnackBar(content: Text(successMessage)));
  } on SpeakrApiException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(e.message)));
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(e.toString())));
  }
}

Future<void> reprocessRecording(
  BuildContext context,
  WidgetRef ref, {
  required int recordingId,
  required ReprocessKind kind,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final container = ProviderScope.containerOf(context, listen: false);
  final api = container.read(speakrApiProvider);

  ReprocessTranscriptionParams? transcriptionParams;
  if (kind == ReprocessKind.transcription) {
    // Pre-fill from the already-loaded recording when available; fall back to
    // an empty Recording shell so the dialog still opens if detail hasn't
    // been fetched yet.
    final cached = container
        .read(recordingDetailProvider(recordingId))
        .value;
    transcriptionParams = await showDialog<ReprocessTranscriptionParams>(
      context: context,
      builder: (ctx) => ReprocessTranscriptionDialog(
        recording: cached ?? Recording(id: recordingId),
      ),
    );
    if (transcriptionParams == null) return;
  } else {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: SpeakrColors.bg,
        title: Text('Reprocess summary?', style: SpeakrText.serif(size: 20)),
        content: Text(
          'The current summary will be replaced. Processing happens on the server and may take a few minutes.',
          style: SpeakrText.sans(size: 14, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(
              'Cancel',
              style: SpeakrText.sans(size: 13, color: SpeakrColors.muted),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              'Reprocess',
              style: SpeakrText.sans(
                size: 13,
                weight: FontWeight.w600,
                color: SpeakrColors.ink,
              ),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
  }

  try {
    if (kind == ReprocessKind.transcription) {
      final p = transcriptionParams!;
      await api.reprocessTranscription(
        recordingId,
        transcriptionModel: p.transcriptionModel,
        minSpeakers: p.minSpeakers,
        maxSpeakers: p.maxSpeakers,
        hotwords: p.hotwords,
        initialPrompt: p.initialPrompt,
      );
    } else {
      await api.reprocessSummary(recordingId);
    }
    container.invalidate(recordingDetailProvider(recordingId));
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          kind == ReprocessKind.transcription
              ? 'Transcription queued — refresh in a moment'
              : 'Summary queued — refresh in a moment',
        ),
      ),
    );
  } on SpeakrApiException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(e.message)));
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(e.toString())));
  }
}

Future<void> deleteRecording(
  BuildContext context,
  WidgetRef ref, {
  required int recordingId,
}) async {
  final goRouter = GoRouter.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final container = ProviderScope.containerOf(context, listen: false);
  final api = container.read(speakrApiProvider);
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: SpeakrColors.bg,
      title: Text('Delete recording?', style: SpeakrText.serif(size: 20)),
      content: Text(
        'This permanently deletes the recording, its transcript, and its audio. This cannot be undone.',
        style: SpeakrText.sans(size: 14, height: 1.4),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(
            'Cancel',
            style: SpeakrText.sans(size: 13, color: SpeakrColors.muted),
          ),
        ),
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          style: TextButton.styleFrom(foregroundColor: SpeakrColors.danger),
          child: Text(
            'Delete',
            style: SpeakrText.sans(
              size: 13,
              weight: FontWeight.w600,
              color: SpeakrColors.danger,
            ),
          ),
        ),
      ],
    ),
  );
  if (confirmed != true) return;
  try {
    await api.deleteRecording(recordingId);
    container.read(uploadKickProvider.notifier).state++;
    container.invalidate(recordingDetailProvider(recordingId));
    if (goRouter.canPop()) goRouter.pop();
    messenger.showSnackBar(
      const SnackBar(content: Text('Recording deleted')),
    );
  } on SpeakrApiException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(e.message)));
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(e.toString())));
  }
}

/// Label/subtitle for the "Save as…" menu entry, or null when the platform
/// can't export (iOS) or the server says there is no audio.
({String label, String subtitle})? saveAsMenuText(
  AudioExporter exporter,
  Recording recording,
) {
  if (!exporter.isSupported || recording.audioAvailable == false) return null;
  return (
    label: 'Save as…',
    subtitle: exporter.usesShareSheet
        ? 'Share the audio file or save it to your files'
        : 'Save the audio file to a folder',
  );
}

/// Downloads the recording's audio and hands it to the platform exporter
/// (share sheet on Android, Save dialog on Windows), with a progress
/// snackbar while downloading.
Future<void> saveRecordingAs(
  BuildContext context, {
  required Recording recording,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final container = ProviderScope.containerOf(context, listen: false);
  final api = container.read(speakrApiProvider);
  final exporter = container.read(audioExporterProvider);
  final progress = ValueNotifier<double?>(null);
  final bar = messenger.showSnackBar(
    SnackBar(
      duration: const Duration(hours: 1),
      content: ValueListenableBuilder<double?>(
        valueListenable: progress,
        builder: (_, v, _) => Text(
          v == null
              ? 'Downloading audio…'
              : 'Downloading audio… ${(v * 100).round()}%',
        ),
      ),
    ),
  );
  var barOpen = true;
  void closeBar() {
    if (!barOpen) return;
    barOpen = false;
    bar.close();
  }

  try {
    final result = await exportRemoteRecording(
      api: api,
      exporter: exporter,
      recording: recording,
      onProgress: (received, total) {
        if (total > 0) progress.value = received / total;
      },
      onDownloaded: closeBar,
    );
    final msg = exportResultMessage(result);
    if (msg != null) messenger.showSnackBar(SnackBar(content: Text(msg)));
  } on SpeakrApiException catch (e) {
    closeBar();
    messenger.showSnackBar(
      SnackBar(content: Text('Could not download audio: ${e.message}')),
    );
  } catch (e) {
    closeBar();
    messenger.showSnackBar(SnackBar(content: Text('Could not save audio: $e')));
  } finally {
    // Not disposing [progress]: the closing snackbar may still listen to it
    // during its exit animation. It is garbage once that finishes.
    closeBar();
  }
}
