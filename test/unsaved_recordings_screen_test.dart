import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:speakr_app/features/settings/unsaved_recordings_screen.dart';
import 'package:speakr_app/services/preferences/time_format_preference.dart';
import 'package:speakr_app/services/preferences/time_format_providers.dart';
import 'package:speakr_app/services/recordings/live_recording_files.dart';

void main() {
  Widget host(List<OrphanRecording> orphans) => ProviderScope(
        overrides: [
          orphanRecordingsProvider.overrideWith((ref) async => orphans),
          timeFormatPreferenceProvider
              .overrideWith((ref) async => TimeFormatPreference.twentyFourHour),
        ],
        child: const MaterialApp(home: UnsavedRecordingsScreen()),
      );

  testWidgets('says so when nothing is left over', (tester) async {
    await tester.pumpWidget(host(const []));
    await tester.pumpAndSettle();

    expect(find.text('No unsaved recordings on this device.'), findsOneWidget);
    expect(find.text('Upload'), findsNothing);
  });

  testWidgets('lists each leftover recording with upload and delete',
      (tester) async {
    final started = DateTime(2026, 11, 20, 14, 5);
    await tester.pumpWidget(host([
      OrphanRecording(
        file: File('speakr_${started.millisecondsSinceEpoch}.m4a'),
        bytes: 62 * 1024 * 1024,
        modified: started,
        startedAt: started,
      ),
    ]));
    await tester.pumpAndSettle();

    expect(find.textContaining('14:05'), findsOneWidget);
    expect(find.text('AUDIO · 62 MB'), findsOneWidget);
    expect(find.text('Upload'), findsOneWidget);

    // Delete asks first and leaves the file alone on Cancel.
    await tester.tap(find.byType(InkResponse).last);
    await tester.pumpAndSettle();
    expect(find.text('Delete recording?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Delete recording?'), findsNothing);
  });
}
