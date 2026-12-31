import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:papra_android/core/local/backup_verify.dart';
import 'package:papra_android/core/local/backup_writer.dart';
import 'package:papra_android/core/local/local_library.dart';
import 'package:papra_android/core/local/search_text.dart';
import 'package:papra_android/core/network/models.dart';
import 'package:papra_android/features/offline/backup_decoder.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  late Directory root;
  late LocalLibrary library;

  Future<String> fakeExtract(String path, String mimeType) => File(path).readAsString();

  setUp(() async {
    root = await Directory.systemTemp.createTemp('papra_library');
    library = await LocalLibrary.open(root,
        factory: databaseFactoryFfi, extract: fakeExtract);
  });

  tearDown(() async {
    await library.close();
    await root.delete(recursive: true);
  });

  Future<String> import(String name, String text, {String? folderId}) async {
    final source = File('${root.path}/source_$name')..writeAsStringSync(text);
    final id = await library.importFile(source.path, name, folderId: folderId);
    await library.idle;
    return id;
  }

  test('search folds Arabic and French spelling variants', () {
    expect(normalizeForSearch('إِمْتِحَان'), 'امتحان');
    expect(normalizeForSearch('Relevé'), 'releve');
  });

  test('imports and searches content', () async {
    await import('notes.txt', 'Relevé de notes مدرسة');
    expect((await library.listDocuments(search: 'releve مدرسه')).documentsCount, 1);
    expect((await library.listDocuments(search: 'absent')).documentsCount, 0);
  });

  test('trash, restore and permanent delete', () async {
    final id = await import('a.txt', 'a');
    await library.deleteDocument(id); // not in the trash yet: ignored
    expect(await library.getDocument(id), isNotNull);
    await library.trashDocument(id);
    expect((await library.listDocuments()).documentsCount, 0);
    await library.restoreDocument(id);
    expect((await library.listDocuments()).documentsCount, 1);
    await library.trashDocument(id);
    await library.emptyTrash();
    expect(await library.getDocument(id), isNull);
  });

  test('tags attach to documents', () async {
    final id = await import('a.txt', 'a');
    await library.createTag('School', '#ff0000', null);
    final tag = (await library.listTags()).single;
    await library.addTag(id, tag.id);
    await library.addTag(id, tag.id);
    expect((await library.getDocument(id))!.tags.single.name, 'School');
  });

  test('folders: no cycles, forced delete trashes documents', () async {
    await library.createFolder('outer', null);
    final outer = (await library.listFolders()).single;
    await library.createFolder('inner', outer.id);
    final inner = (await library.listFolders()).firstWhere((f) => f.name == 'inner');
    await expectLater(library.updateFolder(outer.id, parentId: inner.id), throwsStateError);
    final id = await import('a.txt', 'a', folderId: inner.id);
    await expectLater(library.deleteFolder(outer.id), throwsStateError);
    await library.deleteFolder(outer.id, force: true);
    expect(await library.listFolders(), isEmpty);
    expect((await library.getDocument(id))!.isDeleted, isTrue);
  });

  test('tagging rules apply on import', () async {
    await library.createTag('School', '#ff0000', null);
    final tag = (await library.listTags()).single;
    await library.createTaggingRule(
      name: 'exams',
      enabled: true,
      matchMode: 'all',
      conditions: const [
        PapraTaggingCondition(field: 'content', operator: 'contains', value: 'امتحان'),
      ],
      tagIds: [tag.id],
    );
    final match = await import('a.txt', 'إمتحان الفصل الأول');
    final other = await import('b.txt', 'shopping');
    expect((await library.getDocument(match))!.tags.single.name, 'School');
    expect((await library.getDocument(other))!.tags, isEmpty);
  });

  test('backup round trip keeps folders and tags, skipping duplicates', () async {
    await library.createFolder('School', null);
    final folder = (await library.listFolders()).single;
    final id = await import('نقاط.txt', 'grades', folderId: folder.id);
    await library.createTag('Marks', '#00ff00', null);
    await library.addTag(id, (await library.listTags()).single.id);

    final key = generateBackupKey();
    final binned = await import('old.txt', 'x' * 200000);
    await library.trashDocument(binned);
    final file = File('${root.path}/test.papra-backup');
    await library.exportBackup(key, file.path);
    final target = Directory('${root.path}/extracted');
    final manifest = await extractBackupToDirectory(
        sourcePath: file.path, hexKek: key, targetDir: target.path);

    final second = await LocalLibrary.open(Directory('${root.path}/second'),
        factory: databaseFactoryFfi, extract: fakeExtract);
    expect(await damagedDocuments(manifest, target), isEmpty);
    expect(await second.importExtractedBackup(manifest, target), (imported: 2, skipped: 0));
    expect(await second.importExtractedBackup(manifest, target), (imported: 0, skipped: 2));
    final restored = (await second.listDocuments()).documents.single;
    expect(restored.name, 'نقاط.txt');
    expect(restored.tags.single.name, 'Marks');
    final trashed = (await second.listDocuments(deleted: true)).documents.single;
    expect(trashed.name, 'old.txt');
    expect(trashed.size, 200000);
    expect((await second.listFolders()).single.name, 'School');
    await second.close();
  });
}
