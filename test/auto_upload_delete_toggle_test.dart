import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speakr_app/features/auto_upload/auto_upload_controller.dart';
import 'package:speakr_app/features/auto_upload/auto_upload_settings.dart';
import 'package:speakr_app/features/auto_upload/auto_upload_settings_screen.dart';
import 'package:speakr_app/features/auto_upload/auto_upload_settings_store.dart';
import 'package:speakr_app/widgets/settings_row.dart';

const _toggleLabel = 'Delete recordings after successful upload';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('delete-after-upload toggle', () {
    late List<FolderUploadConfig> counted;

    Future<Widget> host({
      required bool deleteAfterUpload,
      required int? keptCount,
    }) async {
      SharedPreferences.setMockInitialValues({
        'auto_upload.folders': jsonEncode([
          {
            'id': 'f1',
            'enabled': true,
            'folderPath': 'C:/Recordings',
            'deleteAfterUpload': deleteAfterUpload,
          },
        ]),
      });
      counted = [];
      return ProviderScope(
        overrides: [
          keptUploadedFileCounterProvider.overrideWithValue((config) async {
            counted.add(config);
            return keptCount;
          }),
        ],
        child: const MaterialApp(home: FolderUploadEditScreen(configId: 'f1')),
      );
    }

    Future<void> pumpHost(
      WidgetTester tester, {
      required bool deleteAfterUpload,
      required int? keptCount,
    }) async {
      // Tall enough that the lazy ListView builds the Filtering group.
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        await host(deleteAfterUpload: deleteAfterUpload, keptCount: keptCount),
      );
      await tester.pumpAndSettle();
    }

    Future<void> tapToggle(WidgetTester tester) async {
      final toggle = find.descendant(
        of: find.widgetWithText(SettingsRow, _toggleLabel),
        matching: find.byType(SettingsToggle),
      );
      await tester.tap(toggle);
      await tester.pumpAndSettle();
    }

    Future<bool> storedValue() async {
      final store = await AutoUploadSettingsStore.open();
      return store.findById('f1')!.deleteAfterUpload;
    }

    bool shownValue(WidgetTester tester) => tester
        .widget<SettingsToggle>(
          find.descendant(
            of: find.widgetWithText(SettingsRow, _toggleLabel),
            matching: find.byType(SettingsToggle),
          ),
        )
        .value;

    testWidgets('OFF subtitle states what turning it on deletes', (
      tester,
    ) async {
      await pumpHost(tester, deleteAfterUpload: false, keptCount: 0);
      expect(
        find.textContaining(
          'deletes those already-uploaded files on the '
          'next scan',
        ),
        findsOneWidget,
      );
    });

    testWidgets('warns with the count when kept uploads exist', (tester) async {
      await pumpHost(tester, deleteAfterUpload: false, keptCount: 3);
      await tapToggle(tester);

      expect(find.text('Delete uploaded recordings?'), findsOneWidget);
      expect(
        find.textContaining(
          '3 recordings in this folder were already '
          'uploaded and kept',
        ),
        findsOneWidget,
      );
      expect(counted.single.id, 'f1');
    });

    testWidgets('Cancel leaves the toggle OFF', (tester) async {
      await pumpHost(tester, deleteAfterUpload: false, keptCount: 1);
      await tapToggle(tester);
      expect(
        find.textContaining('1 recording in this folder was already'),
        findsOneWidget,
      );

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.text('Delete uploaded recordings?'), findsNothing);
      expect(await storedValue(), isFalse);
      expect(shownValue(tester), isFalse);
    });

    testWidgets('confirming turns it ON', (tester) async {
      await pumpHost(tester, deleteAfterUpload: false, keptCount: 2);
      await tapToggle(tester);

      await tester.tap(find.text('Turn on'));
      await tester.pumpAndSettle();

      expect(await storedValue(), isTrue);
      expect(shownValue(tester), isTrue);
    });

    testWidgets('no kept uploads: turns ON without a dialog', (tester) async {
      await pumpHost(tester, deleteAfterUpload: false, keptCount: 0);
      await tapToggle(tester);

      expect(find.text('Delete uploaded recordings?'), findsNothing);
      expect(await storedValue(), isTrue);
    });

    testWidgets('folder cannot be listed: still warns, without a number', (
      tester,
    ) async {
      await pumpHost(tester, deleteAfterUpload: false, keptCount: null);
      await tapToggle(tester);

      expect(
        find.textContaining(
          'Recordings in this folder that were already '
          'uploaded and kept will be deleted',
        ),
        findsOneWidget,
      );
    });

    testWidgets('turning it OFF never asks', (tester) async {
      await pumpHost(tester, deleteAfterUpload: true, keptCount: 5);
      await tapToggle(tester);

      expect(find.text('Delete uploaded recordings?'), findsNothing);
      expect(counted, isEmpty);
      expect(await storedValue(), isFalse);
    });
  });

  group('countKeptUploadedFiles', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('kept_uploaded_test_');
    });

    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    Future<String> signature(File f) async {
      final s = await f.stat();
      return '${s.size}:${s.modified.millisecondsSinceEpoch}';
    }

    test('counts only files whose upload marker still matches', () async {
      final kept = File(p.join(dir.path, 'kept.m4a'))..writeAsStringSync('a');
      final replaced = File(p.join(dir.path, 'replaced.m4a'))
        ..writeAsStringSync('bb');
      File(p.join(dir.path, 'new.m4a')).writeAsStringSync('ccc');

      SharedPreferences.setMockInitialValues({});
      final store = await AutoUploadSettingsStore.open();
      await store.markUploadedFile(kept.path, await signature(kept));
      // Same path, different content than what was uploaded.
      await store.markUploadedFile(replaced.path, '999:1');
      // A marker for a file in another folder.
      await store.markUploadedFile(
        p.join(Directory.systemTemp.path, 'elsewhere.m4a'),
        '1:1',
      );

      final config = FolderUploadConfig(id: 'f1', folderPath: dir.path);
      expect(await countKeptUploadedFiles(config, store), 1);
    });

    test('is 0 for a folder with no upload markers', () async {
      File(p.join(dir.path, 'a.m4a')).writeAsStringSync('a');
      SharedPreferences.setMockInitialValues({});
      final store = await AutoUploadSettingsStore.open();
      final config = FolderUploadConfig(id: 'f1', folderPath: dir.path);
      expect(await countKeptUploadedFiles(config, store), 0);
    });
  });
}
