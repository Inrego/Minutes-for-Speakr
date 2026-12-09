import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/providers.dart';
import '../../services/export/audio_exporter.dart';
import '../../services/preferences/time_format_preference.dart';
import '../../services/preferences/time_format_providers.dart';
import '../../services/recordings/live_recording_files.dart';
import '../../theme/colors.dart';
import '../../theme/typography.dart';
import '../../utils/formatters.dart';
import '../../widgets/mono_eyebrow.dart';
import '../../widgets/speakr_icons.dart';
import '../library/library_controller.dart';

/// Lists live recordings that were never uploaded (a failed Save, a crash,
/// the app being killed mid-session) and lets the user upload, save
/// elsewhere ("Save as…": share sheet on Android, Save dialog on Windows)
/// or delete each one. Reached from Settings and from the launch prompt.
/// File name offered when saving an unsaved recording elsewhere, e.g.
/// `Minutes recording 2026-11-20 14.05.m4a` (local time it started).
String orphanExportFileName(OrphanRecording r) {
  String two(int v) => v.toString().padLeft(2, '0');
  final t = r.startedAt;
  final ext = r.isVideo ? 'mp4' : 'm4a';
  return 'Minutes recording ${t.year}-${two(t.month)}-${two(t.day)} '
      '${two(t.hour)}.${two(t.minute)}.$ext';
}

class UnsavedRecordingsScreen extends ConsumerStatefulWidget {
  const UnsavedRecordingsScreen({super.key});

  static const route = '/settings/unsaved-recordings';

  @override
  ConsumerState<UnsavedRecordingsScreen> createState() =>
      _UnsavedRecordingsScreenState();
}

class _UnsavedRecordingsScreenState
    extends ConsumerState<UnsavedRecordingsScreen> {
  /// Upload progress (0..1, or null while unknown) by file path.
  final _uploading = <String, double?>{};

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _upload(OrphanRecording r) async {
    final key = r.file.path;
    if (_uploading.containsKey(key)) return;
    // The list may be stale; never upload a file a session now owns.
    if (ref.read(liveSessionPathProvider) == key) return;
    setState(() => _uploading[key] = null);
    try {
      await uploadOrphanRecording(
        ref.read(speakrApiProvider),
        r,
        onProgress: (sent, total) {
          if (!mounted || total <= 0) return;
          setState(() => _uploading[key] = sent / total);
        },
      );
      ref.read(uploadKickProvider.notifier).state++;
      _snack('Recording uploaded.');
    } catch (e) {
      _snack('Upload failed: $e');
    } finally {
      if (mounted) {
        setState(() => _uploading.remove(key));
        ref.invalidate(orphanRecordingsProvider);
      }
    }
  }

  Future<void> _saveAs(OrphanRecording r) async {
    // The list may be stale; never hand out a file a session now owns.
    if (ref.read(liveSessionPathProvider) == r.file.path) return;
    try {
      final result = await ref
          .read(audioExporterProvider)
          .export(FileExportSource(r.file), fileName: orphanExportFileName(r));
      final msg = exportResultMessage(result);
      if (msg != null) _snack(msg);
    } catch (e) {
      _snack('Could not save the recording: $e');
    }
  }

  Future<void> _delete(OrphanRecording r, String when) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: SpeakrColors.bg,
        title: Text('Delete recording?', style: SpeakrText.serif(size: 20)),
        content: Text(
          'The recording from $when (${formatBytes(r.bytes)}) is only on '
          'this device. Deleting it cannot be undone.',
          style: SpeakrText.sans(size: 14, color: SpeakrColors.ink2),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('Delete',
                style: SpeakrText.sans(size: 14, color: SpeakrColors.danger)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await r.file.delete();
    } catch (e) {
      _snack('Could not delete: $e');
    }
    if (mounted) ref.invalidate(orphanRecordingsProvider);
  }

  @override
  Widget build(BuildContext context) {
    final orphans = ref.watch(orphanRecordingsProvider);
    final canExport = ref.watch(audioExporterProvider).isSupported;
    final pref = ref.watch(timeFormatPreferenceProvider).asData?.value ??
        TimeFormatPreference.system;
    final use24 = resolveUse24Hour(pref, context);

    return Scaffold(
      backgroundColor: SpeakrColors.bg,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
              child: Row(
                children: [
                  GhostIconButton(
                    icon: SpeakrIcon.back,
                    onTap: () => context.pop(),
                  ),
                  const Padding(
                    padding: EdgeInsets.only(left: 4),
                    child: MonoEyebrow('Unsaved recordings', size: 10),
                  ),
                  const Spacer(),
                  GhostIconButton(
                    icon: SpeakrIcon.refresh,
                    onTap: () => ref.invalidate(orphanRecordingsProvider),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Unsaved recordings',
                      style: SpeakrText.serif(size: 28, height: 1.1)),
                  const SizedBox(height: 6),
                  Text(
                    'Live recordings on this device that never reached the '
                    'server, for example after a failed Save or when the app '
                    'was closed mid-recording.',
                    style: SpeakrText.sans(size: 13, color: SpeakrColors.muted),
                  ),
                ],
              ),
            ),
            ...orphans.when(
              loading: () => const [
                Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(
                    child: CircularProgressIndicator(color: SpeakrColors.ink),
                  ),
                ),
              ],
              error: (e, _) => [_Message('Could not look for recordings: $e')],
              data: (list) => list.isEmpty
                  ? const [_Message('No unsaved recordings on this device.')]
                  : [
                      for (final r in list)
                        _OrphanRow(
                          recording: r,
                          when: _describe(r.startedAt, use24),
                          progress: _uploading[r.file.path],
                          uploading: _uploading.containsKey(r.file.path),
                          onUpload: () => _upload(r),
                          onSaveAs: canExport ? () => _saveAs(r) : null,
                          onDelete: () =>
                              _delete(r, _describe(r.startedAt, use24)),
                        ),
                    ],
            ),
          ],
        ),
      ),
    );
  }

  static String _describe(DateTime when, bool use24) =>
      '${formatRelativeDay(when)}, ${formatHourMinute(when, use24Hour: use24)}';
}

class _Message extends StatelessWidget {
  const _Message(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: SpeakrColors.line)),
      ),
      child: Text(text,
          style: SpeakrText.sans(size: 14, color: SpeakrColors.muted)),
    );
  }
}

class _OrphanRow extends StatelessWidget {
  const _OrphanRow({
    required this.recording,
    required this.when,
    required this.progress,
    required this.uploading,
    required this.onUpload,
    required this.onSaveAs,
    required this.onDelete,
  });

  final OrphanRecording recording;
  final String when;
  final double? progress;
  final bool uploading;
  final VoidCallback onUpload;

  /// "Save as…"; null where the platform can't export (iOS).
  final VoidCallback? onSaveAs;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final kind = recording.isVideo ? 'VIDEO' : 'AUDIO';
    final status = uploading
        ? (progress == null
            ? 'UPLOADING…'
            : 'UPLOADING ${(progress! * 100).round()}%')
        : '$kind · ${formatBytes(recording.bytes).toUpperCase()}';
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 12, 16, 12),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: SpeakrColors.line)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(when,
                    style: SpeakrText.sans(size: 14, color: SpeakrColors.ink)),
                const SizedBox(height: 4),
                Text(status, style: SpeakrText.mono(size: 10)),
              ],
            ),
          ),
          TextButton(
            onPressed: uploading ? null : onUpload,
            child: Text('Upload',
                style: SpeakrText.sans(
                    size: 14,
                    color: uploading ? SpeakrColors.muted : SpeakrColors.ink)),
          ),
          if (onSaveAs != null)
            Tooltip(
              message: 'Save as…',
              child: GhostIconButton(
                icon: SpeakrIcon.download,
                onTap: uploading ? null : onSaveAs,
              ),
            ),
          GhostIconButton(
            icon: SpeakrIcon.trash,
            onTap: uploading ? null : onDelete,
          ),
        ],
      ),
    );
  }
}
