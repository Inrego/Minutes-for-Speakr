import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speakr_app/features/auto_upload/auto_upload_settings.dart';
import 'package:speakr_app/features/auto_upload/auto_upload_settings_store.dart';

const _tree =
    'content://com.android.externalstorage.documents/tree/primary%3ARecordings%2FCall';
String _doc(String name) =>
    '$_tree/document/primary%3ARecordings%2FCall%2F${Uri.encodeComponent(name)}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<AutoUploadSettingsStore> openWith(Map<String, Object> initial) async {
    SharedPreferences.setMockInitialValues(initial);
    return AutoUploadSettingsStore.open();
  }

  group('legacy path → document URI key migration', () {
    test('remaps error and uploaded-file entries by basename', () async {
      final store = await openWith({
        'auto_upload.file_errors': jsonEncode({
          '/storage/emulated/0/Recordings/Call/a.m4a': 'bad duration',
          '/storage/emulated/0/Other/c.m4a': 'unrelated folder',
        }),
        'auto_upload.uploaded_files': jsonEncode({
          '/storage/emulated/0/Recordings/Call/b.mp3': '12345',
        }),
      });

      final remap = store.legacyKeyRemap(
        '/storage/emulated/0/Recordings/Call',
        {'a.m4a': _doc('a.m4a'), 'b.mp3': _doc('b.mp3'), 'z.wav': _doc('z.wav')},
      );
      expect(remap, {
        '/storage/emulated/0/Recordings/Call/a.m4a': _doc('a.m4a'),
        '/storage/emulated/0/Recordings/Call/b.mp3': _doc('b.mp3'),
      });

      await store.remapFileKeys(remap);

      expect(store.readFileErrors(), {
        _doc('a.m4a'): 'bad duration',
        '/storage/emulated/0/Other/c.m4a': 'unrelated folder',
      });
      // The already-uploaded marker survives with its signature, so the
      // migrated install will delete b.mp3 instead of uploading it twice.
      expect(store.readUploadedFiles(), {_doc('b.mp3'): '12345'});
    });

    test('tolerates a trailing slash and Windows separators', () async {
      final store = await openWith({
        'auto_upload.uploaded_files': jsonEncode({
          r'C:\Recordings\x.wav': '1',
        }),
      });
      final remap = store.legacyKeyRemap(
        r'C:\Recordings\',
        {'x.wav': 'new-key'},
      );
      expect(remap, {r'C:\Recordings\x.wav': 'new-key'});
    });

    test('leaves stores untouched when nothing matches', () async {
      final store = await openWith({
        'auto_upload.file_errors': jsonEncode({'/a/b.m4a': 'x'}),
      });
      final remap = store.legacyKeyRemap('/other', {'b.m4a': 'k'});
      expect(remap, isEmpty);
      await store.remapFileKeys(remap);
      expect(store.readFileErrors(), {'/a/b.m4a': 'x'});
    });
  });

  group('deleteAfterUpload migration', () {
    final legacyFolders = jsonEncode([
      {'id': 'legacy', 'enabled': true, 'folderPath': '/calls'},
    ]);

    test('legacy saved config without the key loads as ON', () async {
      final store = await openWith({'auto_upload.folders': legacyFolders});
      expect(store.readAll().single.deleteAfterUpload, isTrue);
    });

    test('migrated value is persisted explicitly on the next write', () async {
      final store = await openWith({'auto_upload.folders': legacyFolders});
      await store.writeAll(store.readAll());
      final prefs = await SharedPreferences.getInstance();
      final raw = jsonDecode(prefs.getString('auto_upload.folders')!) as List;
      expect((raw.single as Map)['deleteAfterUpload'], isTrue);
      expect(store.readAll().single.deleteAfterUpload, isTrue);
    });

    test('a new folder entry defaults to OFF and stays OFF', () async {
      final store = await openWith({});
      await store.writeAll([FolderUploadConfig.newEntry(folderPath: '/x')]);
      expect(store.readAll().single.deleteAfterUpload, isFalse);
    });

    test('explicit values round-trip and copyWith toggles', () {
      const off = FolderUploadConfig(id: '1');
      expect(off.deleteAfterUpload, isFalse);
      expect(
        FolderUploadConfig.fromJson(off.toJson()).deleteAfterUpload,
        isFalse,
      );
      final on = off.copyWith(deleteAfterUpload: true);
      expect(FolderUploadConfig.fromJson(on.toJson()).deleteAfterUpload, isTrue);
      expect(on.copyWith(tagId: 3).deleteAfterUpload, isTrue);
    });
  });

  group('uploadedSignatureMatches', () {
    test('size:mtime signatures must match exactly', () {
      expect(uploadedSignatureMatches('10:1000', '10:1000'), isTrue);
      expect(uploadedSignatureMatches('10:1000', '10:2000'), isFalse);
      expect(uploadedSignatureMatches('10:1000', '11:1000'), isFalse);
    });

    test('a legacy size-only marker matches on size', () {
      expect(uploadedSignatureMatches('10', '10:1000'), isTrue);
      expect(uploadedSignatureMatches('10', '100:1000'), isFalse);
    });

    test('missing values never match', () {
      expect(uploadedSignatureMatches(null, '10:1'), isFalse);
      expect(uploadedSignatureMatches('10:1', null), isFalse);
    });
  });
}
