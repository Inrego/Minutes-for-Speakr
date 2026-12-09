import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/live/live_controller.dart';
import '../features/settings/unsaved_recordings_screen.dart';
import '../routing/router.dart';
import '../services/credentials_store.dart';
import '../services/preferences/time_format_preference.dart';
import '../services/preferences/time_format_providers.dart';
import '../services/recordings/live_recording_files.dart';
import '../theme/colors.dart';
import '../theme/typography.dart';
import '../utils/formatters.dart';

/// Once per launch, after sign-in, looks for live recordings that were
/// never uploaded and offers to review them. Mounted in
/// `MaterialApp.builder`, so dialogs go through [speakrNavigatorKey].
class UnsavedRecordingsPrompt extends ConsumerStatefulWidget {
  const UnsavedRecordingsPrompt({super.key, required this.child});
  final Widget child;

  /// Lets the router settle and an auto-record session that starts at
  /// launch publish its file before the scan.
  static const scanDelay = Duration(seconds: 2);

  @override
  ConsumerState<UnsavedRecordingsPrompt> createState() =>
      _UnsavedRecordingsPromptState();
}

class _UnsavedRecordingsPromptState
    extends ConsumerState<UnsavedRecordingsPrompt> {
  bool _checked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeCheck());
  }

  void _maybeCheck() {
    if (_checked || !mounted) return;
    // Uploading needs a server; wait until the user has signed in.
    if (ref.read(currentCredentialsProvider).value == null) return;
    _checked = true;
    Future<void>.delayed(UnsavedRecordingsPrompt.scanDelay, _check);
  }

  Future<void> _check() async {
    if (!mounted) return;
    // On Android a recording can outlive the Activity (issue #16). Wait
    // until this engine has adopted it, so its file isn't offered here.
    try {
      await ref
          .read(recordingControllerProvider.notifier)
          .recorderReady
          .timeout(const Duration(seconds: 10));
    } catch (_) {
      // Probe hung: scan anyway; the in-use guards still apply.
    }
    if (!mounted) return;
    final List<OrphanRecording> found;
    try {
      final activePath = ref.read(liveSessionPathProvider);
      found = await findOrphanRecordings(
        dirs: await recoveryScanDirectories(),
        activePath: activePath,
        sessionActive: activePath != null,
      );
    } catch (e) {
      debugPrint('[recovery] launch scan failed: $e');
      return;
    }
    if (found.isEmpty || !mounted) return;
    final navCtx = speakrNavigatorKey.currentContext;
    if (navCtx == null || !navCtx.mounted) return;
    final pref = ref.read(timeFormatPreferenceProvider).asData?.value ??
        TimeFormatPreference.system;
    final newest = found.first.startedAt;
    final when = '${formatRelativeDay(newest)}, '
        '${formatHourMinute(newest, use24Hour: resolveUse24Hour(pref, navCtx))}';
    final body = found.length == 1
        ? 'A recording from $when (${formatBytes(found.first.bytes)}) was '
            'never uploaded. It is still on this device.'
        : '${found.length} recordings, the newest from $when, were never '
            'uploaded. They are still on this device.';
    final review = await showDialog<bool>(
      context: navCtx,
      builder: (ctx) => AlertDialog(
        backgroundColor: SpeakrColors.bg,
        title: Text(
          found.length == 1
              ? 'Unsaved recording found'
              : 'Unsaved recordings found',
          style: SpeakrText.serif(size: 20),
        ),
        content: Text(body,
            style: SpeakrText.sans(size: 14, color: SpeakrColors.ink2)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Later'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Review'),
          ),
        ],
      ),
    );
    if (review == true && mounted) {
      await ref.read(routerProvider).push(UnsavedRecordingsScreen.route);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(currentCredentialsProvider, (_, __) => _maybeCheck());
    return widget.child;
  }
}
