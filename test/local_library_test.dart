import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:papra_android/core/local/local_library.dart';
import 'package:papra_android/core/local/search_text.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  late Directory root;
  late LocalLibrary library;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('papra_library');
    library = await LocalLibrary.open(root, factory: databaseFactoryFfi);
  });

  tearDown(() async {
    await library.close();
    await root.delete(recursive: true);
  });

  Future<String> import(String name, String text, {String? folderId}) async {
    final source = File('${root.path}/source_$name')..writeAsStringSync(text);
    return library.importFile(source.path, name, folderId: folderId);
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
}
