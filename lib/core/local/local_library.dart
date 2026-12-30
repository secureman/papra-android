import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../network/models.dart';
import 'local_database.dart';
import 'search_text.dart';

/// The on-device document library: SQLite for metadata, plain files for the
/// originals (stored as `files/<documentId>`).
class LocalLibrary {
  LocalLibrary._(this._db, this._filesDir);

  final Database _db;
  final Directory _filesDir;

  static Future<LocalLibrary> open(Directory root, {DatabaseFactory? factory}) async {
    final files = Directory(p.join(root.path, 'files'));
    await files.create(recursive: true);
    final db = await openLocalDatabase(p.join(root.path, 'library.db'), factory: factory);
    return LocalLibrary._(db, files);
  }

  Future<void> close() => _db.close();

  File _fileFor(String id) => File(p.join(_filesDir.path, id));

  static final _random = Random.secure();

  static String _newId(String prefix) {
    const alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final body = List.generate(24, (_) => alphabet[_random.nextInt(alphabet.length)]).join();
    return '${prefix}_$body';
  }

  static String _now() => DateTime.now().toUtc().toIso8601String();

  // ── Documents ─────────────────────────────────────────────────────────────

  /// Copies [sourcePath] into the library and returns the new document id.
  Future<String> importFile(String sourcePath, String fileName, {String? folderId}) async {
    final id = _newId('doc');
    final stored = await File(sourcePath).copy(_fileFor(id).path);
    final mimeType = mimeTypeFor(fileName);
    try {
      var content = '';
      if (mimeType.startsWith('text/')) {
        try {
          content = await stored.readAsString();
        } on FileSystemException {
          // Not valid UTF-8: keep the file, index the name only.
        }
      }
      await _db.insert('documents', {
        'id': id,
        'name': fileName,
        'file_name': fileName,
        'mime_type': mimeType,
        'size': await stored.length(),
        'folder_id': folderId,
        'content': content,
        'search_text': normalizeForSearch('$fileName\n$content'),
        'created_at': _now(),
      });
    } catch (_) {
      await stored.delete();
      rethrow;
    }
    return id;
  }

  Future<void> exportFile(String documentId, String savePath) =>
      _fileFor(documentId).copy(savePath);

  static const _sortColumns = {
    'createdAt': 'created_at',
    'updatedAt': 'updated_at',
    'name': 'name COLLATE NOCASE',
    'originalSize': 'size',
  };

  Future<DocumentsResponse> listDocuments({
    String search = '',
    bool deleted = false,
    String? tagId,
    int pageIndex = 0,
    int pageSize = 100,
    String sortField = 'createdAt',
    String sortOrder = 'desc',
  }) async {
    final where = <String>[deleted ? 'deleted_at IS NOT NULL' : 'deleted_at IS NULL'];
    final args = <Object?>[];
    // Every word must match the name or the content.
    for (final word in normalizeForSearch(search).split(RegExp(r'\s+'))) {
      if (word.isEmpty) continue;
      where.add('instr(search_text, ?) > 0');
      args.add(word);
    }
    if (tagId != null) {
      where.add('id IN (SELECT document_id FROM document_tags WHERE tag_id = ?)');
      args.add(tagId);
    }
    final clause = where.join(' AND ');
    final total = Sqflite.firstIntValue(
          await _db.rawQuery('SELECT COUNT(*) FROM documents WHERE $clause', args),
        ) ??
        0;
    final column = _sortColumns[sortField] ?? 'created_at';
    final rows = await _db.query(
      'documents',
      where: clause,
      whereArgs: args,
      orderBy: '$column ${sortOrder == 'asc' ? 'ASC' : 'DESC'}',
      limit: pageSize,
      offset: pageIndex * pageSize,
    );
    return DocumentsResponse(documents: await _toDocuments(rows), documentsCount: total);
  }

  Future<PapraDocument?> getDocument(String id) async {
    final rows = await _db.query('documents', where: 'id = ?', whereArgs: [id]);
    if (rows.isEmpty) return null;
    return (await _toDocuments(rows)).first;
  }

  Future<List<PapraDocument>> _toDocuments(List<Map<String, Object?>> rows) async {
    final documents = <PapraDocument>[];
    for (final row in rows) {
      final tagRows = await _db.rawQuery(
        'SELECT t.* FROM tags t JOIN document_tags dt ON dt.tag_id = t.id '
        'WHERE dt.document_id = ? ORDER BY t.name',
        [row['id']],
      );
      documents.add(PapraDocument(
        id: row['id']! as String,
        name: row['name']! as String,
        createdAt: row['created_at']! as String,
        size: row['size']! as int,
        mimeType: row['mime_type']! as String,
        folderId: row['folder_id'] as String?,
        content: row['content']! as String,
        updatedAt: row['updated_at'] as String?,
        deletedAt: row['deleted_at'] as String?,
        isDeleted: row['deleted_at'] != null,
        tags: tagRows.map(_toTag).toList(),
      ));
    }
    return documents;
  }

  Future<void> renameDocument(String id, String name) async {
    final document = await getDocument(id);
    if (document == null) return;
    await _db.update(
      'documents',
      {
        'name': name,
        'search_text': normalizeForSearch('$name\n${document.content}'),
        'updated_at': _now(),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> moveDocument(String id, String? folderId) => _db.update(
        'documents',
        {'folder_id': folderId, 'updated_at': _now()},
        where: 'id = ?',
        whereArgs: [id],
      );

  Future<void> trashDocument(String id) =>
      _db.update('documents', {'deleted_at': _now()}, where: 'id = ?', whereArgs: [id]);

  Future<void> restoreDocument(String id) =>
      _db.update('documents', {'deleted_at': null}, where: 'id = ?', whereArgs: [id]);

  /// Permanently removes a document that is already in the trash.
  Future<void> deleteDocument(String id) async {
    final count = await _db.delete(
      'documents',
      where: 'id = ? AND deleted_at IS NOT NULL',
      whereArgs: [id],
    );
    if (count == 0) return;
    final file = _fileFor(id);
    if (await file.exists()) await file.delete();
  }

  Future<void> emptyTrash() async {
    final rows = await _db.query('documents', columns: ['id'], where: 'deleted_at IS NOT NULL');
    for (final row in rows) {
      await deleteDocument(row['id']! as String);
    }
  }

  // ── Tags ──────────────────────────────────────────────────────────────────

  static PapraTag _toTag(Map<String, Object?> row) => PapraTag(
        id: row['id']! as String,
        name: row['name']! as String,
        color: row['color']! as String,
        description: row['description'] as String?,
      );

  Future<List<PapraTag>> listTags() async =>
      (await _db.query('tags', orderBy: 'name COLLATE NOCASE')).map(_toTag).toList();

  Future<void> createTag(String name, String color, String? description) => _db.insert('tags', {
        'id': _newId('tag'),
        'name': name,
        'color': color,
        'description': description,
      });

  Future<void> updateTag(String id, {String? name, String? color, String? description}) async {
    final values = <String, Object?>{'name': ?name, 'color': ?color, 'description': ?description};
    if (values.isEmpty) return;
    await _db.update('tags', values, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> deleteTag(String id) => _db.delete('tags', where: 'id = ?', whereArgs: [id]);

  Future<void> addTag(String documentId, String tagId) => _db.insert(
        'document_tags',
        {'document_id': documentId, 'tag_id': tagId},
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );

  Future<void> removeTag(String documentId, String tagId) => _db.delete(
        'document_tags',
        where: 'document_id = ? AND tag_id = ?',
        whereArgs: [documentId, tagId],
      );

  // ── Folders ───────────────────────────────────────────────────────────────

  Future<List<PapraFolder>> listFolders() async {
    final rows = await _db.rawQuery(
      'SELECT f.*, (SELECT COUNT(*) FROM documents d WHERE d.folder_id = f.id '
      'AND d.deleted_at IS NULL) AS documents_count FROM folders f '
      'ORDER BY f.name COLLATE NOCASE',
    );
    return [
      for (final row in rows)
        PapraFolder(
          id: row['id']! as String,
          name: row['name']! as String,
          parentId: row['parent_id'] as String?,
          createdAt: row['created_at'] as String?,
          documentsCount: row['documents_count']! as int,
        ),
    ];
  }

  Future<FolderContentsResponse> folderContents(String? folderId) async {
    final folders = (await listFolders()).where((f) => f.parentId == folderId).toList();
    final rows = await _db.query(
      'documents',
      where: folderId == null
          ? 'folder_id IS NULL AND deleted_at IS NULL'
          : 'folder_id = ? AND deleted_at IS NULL',
      whereArgs: folderId == null ? null : [folderId],
      orderBy: 'created_at DESC',
    );
    return FolderContentsResponse(folders: folders, documents: await _toDocuments(rows));
  }

  Future<void> createFolder(String name, String? parentId) => _db.insert('folders', {
        'id': _newId('fld'),
        'name': name,
        'parent_id': parentId,
        'created_at': _now(),
      });

  Future<void> updateFolder(String id, {String? name, String? parentId}) async {
    // Refuse to move a folder inside itself or one of its subfolders.
    if (parentId != null) {
      final parents = {for (final f in await listFolders()) f.id: f.parentId};
      for (String? current = parentId; current != null; current = parents[current]) {
        if (current == id) throw StateError('A folder cannot be moved into itself.');
      }
    }
    final values = <String, Object?>{'name': ?name, 'parent_id': ?parentId};
    if (values.isEmpty) return;
    await _db.update('folders', values, where: 'id = ?', whereArgs: [id]);
  }

  /// Without [force] only empty folders are deleted. With it, subfolders go
  /// too and their documents move to the trash.
  Future<void> deleteFolder(String id, {bool force = false}) async {
    final folders = await listFolders();
    final ids = <String>[id];
    for (var i = 0; i < ids.length; i++) {
      ids.addAll(folders.where((f) => f.parentId == ids[i]).map((f) => f.id));
    }
    final marks = List.filled(ids.length, '?').join(',');
    final documents = Sqflite.firstIntValue(await _db.rawQuery(
          'SELECT COUNT(*) FROM documents WHERE deleted_at IS NULL AND folder_id IN ($marks)',
          ids,
        )) ??
        0;
    if (!force && (ids.length > 1 || documents > 0)) {
      throw StateError('This folder is not empty.');
    }
    await _db.transaction((txn) async {
      await txn.rawUpdate(
        'UPDATE documents SET deleted_at = ? WHERE deleted_at IS NULL AND folder_id IN ($marks)',
        [_now(), ...ids],
      );
      await txn.delete('folders', where: 'id = ?', whereArgs: [id]);
    });
  }

  static String mimeTypeFor(String fileName) =>
      const {
        '.pdf': 'application/pdf',
        '.png': 'image/png',
        '.jpg': 'image/jpeg',
        '.jpeg': 'image/jpeg',
        '.webp': 'image/webp',
        '.gif': 'image/gif',
        '.txt': 'text/plain',
        '.md': 'text/markdown',
        '.csv': 'text/csv',
        '.doc': 'application/msword',
        '.docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        '.xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      }[p.extension(fileName).toLowerCase()] ??
      'application/octet-stream';
}
