import 'dart:async';
import 'dart:io' show Platform;

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/models.dart';
import '../../services/export/audio_exporter.dart';
import '../../services/preferences/time_format_preference.dart';
import '../../services/preferences/time_format_providers.dart';
import '../../theme/colors.dart';
import '../../theme/typography.dart';
import '../../utils/formatters.dart';
import '../../widgets/folder_chip.dart';
import '../../widgets/mono_eyebrow.dart';
import '../../widgets/speakr_icons.dart';
import '../../widgets/status_badge.dart';
import '../../widgets/tag_chip.dart';
import '../auto_upload/auto_upload_controller.dart';
import '../auto_upload/auto_upload_settings_store.dart';
import '../auto_upload/auto_upload_worker.dart';
import '../auto_upload/export_pending_file.dart';
import '../live/live_controller.dart';
import 'library_controller.dart';
import 'library_filter_bar.dart';

class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen>
    with WidgetsBindingObserver {
  bool _searching = false;
  final _searchCtrl = TextEditingController();
  Timer? _pollTimer;
  int _lastSeenScanMs = 0;
  DateTime? _lastInactiveAt;
  bool _resumeRefreshQueued = false;

  static const _pollInterval = Duration(seconds: 5);
  static const _staleRefreshThreshold = Duration(seconds: 30);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pollTimer?.cancel();
    _pollTimer = null;
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _onAppResumed();
    } else {
      // Track when the app last left the foreground so the resume hook can
      // distinguish a casual focus event (or a click-to-focus) from an
      // actual return after a long absence.
      _lastInactiveAt = DateTime.now();
      // Windows desktop's lifecycle signals are spotty, so cancel polling
      // on anything that isn't an explicit resume.
      _pollTimer?.cancel();
      _pollTimer = null;
    }
  }

  void _onAppResumed() {
    if (!mounted) return;
    // On Windows, AppLifecycleState.resumed fires on every window focus —
    // including the click that delivers focus to an unfocused window. Skip
    // the refresh unless the app was actually away long enough for data to
    // plausibly be stale; otherwise the refresh races the InkWell tap and
    // swallows the navigation to the recording detail screen.
    final lastInactiveAt = _lastInactiveAt;
    if (lastInactiveAt != null &&
        DateTime.now().difference(lastInactiveAt) < _staleRefreshThreshold) {
      return;
    }
    if (_resumeRefreshQueued) return;
    _resumeRefreshQueued = true;
    // Defer to the next frame so any in-flight tap on the previous frame
    // dispatches before the provider invalidation rebuilds the list.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _resumeRefreshQueued = false;
      if (!mounted) return;
      _kickLibraryRefresh();
      // _evaluatePolling will run on the rebuild caused by the kick.
    });
  }

  void _kickLibraryRefresh() {
    ref.invalidate(pendingFilesProvider);
    ref.invalidate(pendingFileErrorsProvider);
    ref.read(uploadKickProvider.notifier).state++;
  }

  /// Called from build with the latest items snapshot. Starts a 5s timer
  /// when anything is in flight and cancels it when nothing is.
  void _evaluatePolling(List<LibraryItem>? items) {
    final inFlight = items != null &&
        items.any((it) =>
            it is PendingLibraryItem ||
            (it is RemoteLibraryItem && it.recording.status.isInProgress));
    if (inFlight && _pollTimer == null) {
      _pollTimer = Timer.periodic(_pollInterval, (_) => _tick());
    } else if (!inFlight && _pollTimer != null) {
      _pollTimer!.cancel();
      _pollTimer = null;
    }
  }

  Future<void> _tick() async {
    if (!mounted) return;
    try {
      final store = await ref.read(autoUploadStoreProvider.future);
      await store.reload();
      final scanMs = store.lastScanAt?.millisecondsSinceEpoch ?? 0;
      if (scanMs > _lastSeenScanMs) _lastSeenScanMs = scanMs;
    } catch (_) {
      // Auto-upload store unavailable — still refresh the recordings list.
    }
    if (!mounted) return;
    _kickLibraryRefresh();
  }

  Future<void> _refreshNow() async {
    _kickLibraryRefresh();
    await ref.read(libraryItemsProvider.future);
  }

  @override
  Widget build(BuildContext context) {
    final asyncItems = ref.watch(libraryItemsProvider);
    _evaluatePolling(asyncItems.value);
    final totalCount = asyncItems.value?.length ?? 0;
    final recording = ref.watch(recordingControllerProvider);
    final isRecording = recording.started || recording.uploading;
    return Scaffold(
      backgroundColor: SpeakrColors.bg,
      floatingActionButton: isRecording
          ? null
          : _RecordFab(onTap: () => context.push('/live')),
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _Header(
              searching: _searching,
              searchCtrl: _searchCtrl,
              onToggleSearch: () => setState(() {
                _searching = !_searching;
                if (!_searching) {
                  _searchCtrl.clear();
                  ref.read(libraryFilterProvider.notifier).setQuery(null);
                }
              }),
              onSubmitSearch: (v) {
                ref.read(libraryFilterProvider.notifier).setQuery(v.trim());
              },
              onSettings: () => context.push('/settings'),
              onRefresh: _refreshNow,
            ),
            _Title(total: totalCount),
            const LibraryFilterBar(),
            const SizedBox(height: 8),
            Expanded(
              child: RefreshIndicator(
                color: SpeakrColors.ink,
                onRefresh: _refreshNow,
                child: asyncItems.when(
                  skipLoadingOnReload: true,
                  loading: () => const _Loading(),
                  error: (e, _) => _ErrorView(
                    message: e.toString(),
                    onRetry: () => ref.invalidate(libraryRecordingsProvider),
                  ),
                  data: (items) =>
                      items.isEmpty ? const _Empty() : _ItemsList(items: items),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.searching,
    required this.searchCtrl,
    required this.onToggleSearch,
    required this.onSubmitSearch,
    required this.onSettings,
    required this.onRefresh,
  });
  final bool searching;
  final TextEditingController searchCtrl;
  final VoidCallback onToggleSearch;
  final ValueChanged<String> onSubmitSearch;
  final VoidCallback onSettings;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      child: Row(
        children: [
          Expanded(
            child: searching
                ? TextField(
                    controller: searchCtrl,
                    autofocus: true,
                    onSubmitted: onSubmitSearch,
                    style: SpeakrText.sans(size: 14),
                    decoration: InputDecoration(
                      hintText: 'Search recordings…',
                      isDense: true,
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      hintStyle: SpeakrText.sans(
                        size: 14,
                        color: SpeakrColors.muted,
                      ),
                    ),
                  )
                : const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8),
                    child: MonoEyebrow('Minutes'),
                  ),
          ),
          if (!kIsWeb &&
              !searching &&
              (Platform.isWindows || Platform.isMacOS || Platform.isLinux))
            GhostIconButton(icon: SpeakrIcon.refresh, onTap: onRefresh),
          GhostIconButton(
            icon: searching ? SpeakrIcon.close : SpeakrIcon.search,
            onTap: onToggleSearch,
          ),
          GhostIconButton(icon: SpeakrIcon.settings, onTap: onSettings),
        ],
      ),
    );
  }
}

class _Title extends StatelessWidget {
  const _Title({required this.total});
  final int total;
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Recordings', style: SpeakrText.serif(size: 38, height: 1.05)),
          const SizedBox(height: 6),
          Text(
            total > 0 ? '$total total' : 'No recordings yet',
            style: SpeakrText.sans(size: 13, color: SpeakrColors.muted),
          ),
        ],
      ),
    );
  }
}

class _ItemsList extends StatelessWidget {
  const _ItemsList({required this.items});
  final List<LibraryItem> items;

  @override
  Widget build(BuildContext context) {
    final groups = groupBy<LibraryItem, String>(
      items,
      (i) => formatRelativeDay(i.when),
    );
    final entries = groups.entries.toList();
    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(top: 0, bottom: 120),
      itemCount: entries.length,
      itemBuilder: (_, i) {
        final entry = entries[i];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 14, 24, 6),
              child: MonoEyebrow(entry.key, size: 10),
            ),
            for (final it in entry.value)
              switch (it) {
                RemoteLibraryItem(:final recording) => _RecordingTile(
                  recording: recording,
                ),
                PendingLibraryItem(:final pending) => _PendingTile(
                  pending: pending,
                ),
              },
          ],
        );
      },
    );
  }
}

class _PendingTile extends ConsumerStatefulWidget {
  const _PendingTile({required this.pending});
  final PendingFile pending;

  @override
  ConsumerState<_PendingTile> createState() => _PendingTileState();
}

class _PendingTileState extends ConsumerState<_PendingTile> {
  bool _uploading = false;
  String? _error;

  Future<void> _confirmAndUpload({bool forceFromError = false}) async {
    if (!forceFromError) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          backgroundColor: SpeakrColors.bg,
          title: Text(
            'Upload this recording?',
            style: SpeakrText.serif(size: 20),
          ),
          content: Text(
            '${widget.pending.file.name}\n\n'
            'The file will be uploaded to your Speakr server and removed '
            'from this device.',
            style: SpeakrText.sans(size: 13, color: SpeakrColors.ink2),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Upload'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    setState(() {
      _uploading = true;
      _error = null;
    });
    try {
      await uploadOneFile(widget.pending.file, widget.pending.config);
      final store = await AutoUploadSettingsStore.open();
      final fileStillExists = await widget.pending.file.exists();
      if (!fileStillExists) {
        await store.clearFileError(widget.pending.file.key);
        await store.clearUploadedFile(widget.pending.file.key);
      }
      ref.invalidate(pendingFilesProvider);
      ref.invalidate(pendingFileErrorsProvider);
      ref.read(uploadKickProvider.notifier).state++;
      if (mounted && fileStillExists) {
        setState(() {
          _uploading = false;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _uploading = false;
        _error = e.toString();
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(_error!)));
    }
  }

  Future<void> _showScanError(String errorMessage) async {
    final action = await showDialog<_PendingErrorAction>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: SpeakrColors.bg,
        title: Text(
          "Couldn't process recording",
          style: SpeakrText.serif(size: 20),
        ),
        content: Text(
          errorMessage,
          style: SpeakrText.sans(
            size: 13,
            color: SpeakrColors.ink2,
            height: 1.4,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () =>
                Navigator.pop(dialogCtx, _PendingErrorAction.delete),
            style: TextButton.styleFrom(foregroundColor: SpeakrColors.danger),
            child: const Text('Delete file'),
          ),
          TextButton(
            onPressed: () =>
                Navigator.pop(dialogCtx, _PendingErrorAction.forceUpload),
            child: const Text('Force upload'),
          ),
        ],
      ),
    );
    if (action == null) return;
    switch (action) {
      case _PendingErrorAction.delete:
        await _deleteLocalFile();
        break;
      case _PendingErrorAction.forceUpload:
        await _confirmAndUpload(forceFromError: true);
        break;
    }
  }

  Future<void> _deleteLocalFile() async {
    final deleteError = await deleteLocalAutoUploadFile(widget.pending.file);
    if (deleteError != null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not delete file: $deleteError')),
      );
      return;
    }
    final store = await AutoUploadSettingsStore.open();
    await store.clearFileError(widget.pending.file.key);
    await store.clearUploadedFile(widget.pending.file.key);
    if (!mounted) return;
    ref.invalidate(pendingFilesProvider);
    ref.invalidate(pendingFileErrorsProvider);
  }

  /// Overflow sheet for a local file: the row's own action plus "Save as…".
  Future<void> _showActions({
    required VoidCallback? primary,
    required bool hasError,
  }) {
    final saveAsSubtitle = ref.read(audioExporterProvider).usesShareSheet
        ? 'Share the file or save it to your files'
        : 'Save a copy to a folder';
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: SpeakrColors.bg,
      builder: (sheetCtx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (primary != null)
                ListTile(
                  leading: SpeakrIconView(
                    hasError ? SpeakrIcon.flag : SpeakrIcon.refresh,
                  ),
                  title: Text(
                    hasError ? 'View error' : 'Upload now',
                    style: SpeakrText.sans(size: 14),
                  ),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    primary();
                  },
                ),
              ListTile(
                leading: const SpeakrIconView(SpeakrIcon.download),
                title: Text('Save as…', style: SpeakrText.sans(size: 14)),
                subtitle: Text(
                  saveAsSubtitle,
                  style: SpeakrText.sans(size: 12, color: SpeakrColors.muted),
                ),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  savePendingFileAs(context, widget.pending.file);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.pending;
    final name = p.file.name;
    final errors =
        ref.watch(pendingFileErrorsProvider).asData?.value ??
        const <String, String>{};
    final scanError = errors[p.file.key];
    final hasError = scanError != null;

    void Function()? onTap;
    if (_uploading) {
      onTap = null;
    } else if (hasError) {
      onTap = () => _showScanError(scanError);
    } else {
      onTap = () => _confirmAndUpload();
    }

    final canExport = ref.watch(audioExporterProvider).isSupported;
    void showActions() => _showActions(primary: onTap, hasError: hasError);

    return InkWell(
      onTap: onTap,
      onLongPress: canExport ? showActions : null,
      child: Container(
        padding: EdgeInsets.fromLTRB(24, 14, canExport ? 12 : 24, 14),
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: SpeakrColors.line)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SpeakrText.serif(
                      size: 17,
                      height: 1.25,
                      color: SpeakrColors.ink2,
                      style: FontStyle.italic,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Builder(builder: (context) {
                    final pref = ref.watch(timeFormatPreferenceProvider).asData?.value
                        ?? TimeFormatPreference.system;
                    final use24 = resolveUse24Hour(pref, context);
                    return Text(
                      '${formatHourMinute(p.dateTime, use24Hour: use24)} · ${formatBytes(p.size)}',
                      style: SpeakrText.sans(size: 12, color: SpeakrColors.muted),
                    );
                  }),
                ],
              ),
            ),
            const SizedBox(width: 10),
            if (_uploading)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: SpeakrColors.ink,
                ),
              )
            else if (hasError)
              const _ErrorBadge()
            else
              const _NotUploadedBadge(),
            if (canExport)
              Transform.translate(
                // Centre the 36px hit target on the badge's line.
                offset: const Offset(0, -8),
                child: GhostIconButton(
                  icon: SpeakrIcon.more,
                  size: 16,
                  onTap: showActions,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

enum _PendingErrorAction { delete, forceUpload }

class _NotUploadedBadge extends StatelessWidget {
  const _NotUploadedBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        border: Border.all(color: SpeakrColors.line),
        borderRadius: BorderRadius.circular(100),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: const BoxDecoration(
              color: SpeakrColors.muted,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            'not uploaded',
            style: SpeakrText.mono(size: 10, letterSpacing: 1),
          ),
        ],
      ),
    );
  }
}

class _ErrorBadge extends StatelessWidget {
  const _ErrorBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        border: Border.all(color: SpeakrColors.danger),
        borderRadius: BorderRadius.circular(100),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: const BoxDecoration(
              color: SpeakrColors.danger,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            'error',
            style: SpeakrText.mono(
              size: 10,
              letterSpacing: 1,
              color: SpeakrColors.danger,
            ),
          ),
        ],
      ),
    );
  }
}

class _RecordingTile extends ConsumerWidget {
  const _RecordingTile({required this.recording});
  final Recording recording;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final r = recording;
    final completed = r.status == RecordingStatus.completed;
    // Failed often just means summary generation failed — audio and transcript
    // are usually still viewable, so let the user open it.
    final enterable = completed || r.status == RecordingStatus.failed;
    final time = (r.meetingDate ?? r.createdAt);
    final speakers = (r.participants ?? '')
        .split(',')
        .where((s) => s.trim().isNotEmpty)
        .length;
    final pref = ref.watch(timeFormatPreferenceProvider).asData?.value
        ?? TimeFormatPreference.system;
    final use24 = resolveUse24Hour(pref, context);
    final folders = ref.watch(foldersProvider).value ?? const <Folder>[];
    final folder = r.folder;
    final folderColor = resolveFolderColor(r.folderId, folders);
    return InkWell(
      onTap: enterable ? () => context.push('/recording/${r.id}') : null,
      child: Stack(
        children: [
          if (folder != null)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              child: Container(width: 3, color: folderColor),
            ),
          Container(
            padding: const EdgeInsets.fromLTRB(24, 14, 24, 14),
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: SpeakrColors.line)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (folder != null) ...[
                  Row(
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: folderColor,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        folder.name.toUpperCase(),
                        style: SpeakrText.mono(
                          size: 9.5,
                          color: folderColor,
                          letterSpacing: 1.4,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                ],
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              if (r.isHighlighted)
                                const Padding(
                                  padding: EdgeInsets.only(right: 6),
                                  child:
                                      SpeakrIconView(SpeakrIcon.star, size: 14),
                                ),
                              Flexible(
                                child: Text(
                                  r.title?.isNotEmpty == true
                                      ? r.title!
                                      : 'Untitled recording',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style:
                                      SpeakrText.serif(size: 17, height: 1.25),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _subtitle(time, speakers, use24),
                            style: SpeakrText.sans(
                              size: 12,
                              color: SpeakrColors.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (completed &&
                        r.audioDuration != null &&
                        r.audioDuration! > 0) ...[
                      const SizedBox(width: 10),
                      Text(
                        formatDuration(r.audioDuration!),
                        style: SpeakrText.mono(
                          size: 11,
                          color: SpeakrColors.muted,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                    if (!completed) ...[
                      const SizedBox(width: 10),
                      StatusBadge(status: r.status),
                    ],
                  ],
                ),
                if (r.tags.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: r.tags.map((t) => TagChip(tag: t)).toList(),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _subtitle(DateTime? when, int speakers, bool use24Hour) {
    final t = when == null ? '' : formatHourMinute(when, use24Hour: use24Hour);
    if (speakers > 1) return '$t · $speakers speakers';
    return t;
  }
}

class _Loading extends StatelessWidget {
  const _Loading();
  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: const [
        SizedBox(height: 80),
        Center(
          child: CircularProgressIndicator(
            color: SpeakrColors.ink,
            strokeWidth: 2,
          ),
        ),
      ],
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();
  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 80),
      children: [
        const MonoEyebrow('Empty'),
        const SizedBox(height: 12),
        Text(
          'Nothing to show yet.',
          style: SpeakrText.serif(size: 26, height: 1.15),
        ),
        const SizedBox(height: 14),
        Text(
          'Tap the mic in the corner to make your first recording.',
          style: SpeakrText.sans(
            size: 15,
            height: 1.5,
            color: SpeakrColors.ink2,
          ),
        ),
      ],
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 60),
      children: [
        const MonoEyebrow('Couldn’t load'),
        const SizedBox(height: 8),
        Text(message, style: SpeakrText.sans(size: 14)),
        const SizedBox(height: 16),
        OutlinedButton(onPressed: onRetry, child: const Text('Retry')),
      ],
    );
  }
}

class _RecordFab extends StatelessWidget {
  const _RecordFab({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 64,
      height: 64,
      child: FloatingActionButton(
        onPressed: onTap,
        backgroundColor: SpeakrColors.ink,
        elevation: 8,
        shape: const CircleBorder(),
        child: const SpeakrIconView(
          SpeakrIcon.mic,
          size: 26,
          color: SpeakrColors.bg,
        ),
      ),
    );
  }
}
