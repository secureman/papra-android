import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../network/models.dart';
import 'backup_writer.dart';
import 'local_database.dart';
import 'search_text.dart';
import 'tagging.dart';
import 'text_extractor.dart';

typedef IndexingStatus = ({int done, int total, String name});

/// Progress of the text recognition queue; null when it is empty.
final indexingStatus = ValueNotifier<IndexingStatus?>(null);

/// The on-device document library: SQLite for metadata, plain files for the
/// originals (stored as `files/<documentId>`).
class LocalLibrary {
  LocalLibrary._(this._db, this._filesDir, this._extract);

  final Database _db;
  final Directory _filesDir;
  final TextExtractor _extract;

  Future<void> _indexing = Future.value();

  /// Completes when every queued document has had its text extracted.
  Future<void> get idle => _indexing;

  static Future<LocalLibrary> open(
    Directory root, {
    DatabaseFactory? factory,
    TextExtractor extract = extractDocumentText,
  }) async {
    final files = Directory(p.join(root.path, 'files'));
    await files.create(recursive: true);
    final db = await openLocalDatabase(p.join(root.path, 'library.db'), factory: factory);
    final library = LocalLibrary._(db, files, extract);
    // Finish anything interrupted by the app being closed.
    for (final row in await db.query('documents', columns: ['id'], where: 'indexed = 0')) {
      library._queueIndexing(row['id']! as String);
    }
    return library;
  }

  Future<void> close() async {
    await _indexing;
    await _db.close();
  }

  /// One document at a time: OCR is heavy on a phone.
  void _queueIndexing(String id) {
    _queued++;
    _report();
    _indexing = _indexing.then((_) => _index(id)).catchError((Object _) {}).whenComplete(() {
      _indexed++;
      _currentName = '';
      _report();
    });
  }

  var _queued = 0;
  var _indexed = 0;
  var _currentName = '';

  void _report() {
    if (_indexed == _queued) {
      _queued = _indexed = 0;
      indexingStatus.value = null;
    } else {
      indexingStatus.value = (done: _indexed, total: _queued, name: _currentName);
    }
  }

  Future<void> _index(String id) async {
    final document = await getDocument(id);
    if (document == null) return;
    _currentName = document.name;
    _report();
    var content = document.content;
    var status = 1;
    if (content.isEmpty) {
      try {
        content = await _extract(_fileFor(id).path, document.mimeType);
      } catch (_) {
        status = 2; // Unreadable: keep the file, search by name only.
      }
    }
    // Re-read: the document may have been renamed while OCR was running.
    final current = await getDocument(id);
    if (current == null) return;
    await _db.update(
      'documents',
      {
        'content': content,
        'search_text': normalizeForSearch('${current.name}\n$content'),
        'indexed': status,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    for (final rule in await listTaggingRules()) {
      if (rule.enabled) await _applyRule(rule, id, current.name, content);
    }
  }

  Future<String> _hashOf(File file) async {
    final sink = Sha256().newHashSink();
    await for (final chunk in file.openRead()) {
      sink.add(chunk);
    }
    sink.close();
    final hash = await sink.hash();
    return hash.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  /// When the library last changed, or null if it has no documents.
  Future<DateTime?> lastChanged() async {
    final rows = await _db.query('documents', columns: ['id'], limit: 1);
    if (rows.isEmpty) return null;
    DateTime? latest;
    for (final path in [_db.path, '${_db.path}-wal']) {
      final file = File(path);
      if (!await file.exists()) continue;
      final modified = await file.lastModified();
      if (latest == null || modified.isAfter(latest)) latest = modified;
    }
    return latest;
  }

  Future<String> _copyAndHash(
    File source,
    File target,
    void Function(int done, int total)? onProgress,
  ) async {
    final total = await source.length();
    var done = 0;
    final hasher = Sha256().newHashSink();
    final out = await target.open(mode: FileMode.write);
    try {
      await for (final chunk in source.openRead()) {
        await out.writeFrom(chunk);
        hasher.add(chunk);
        done += chunk.length;
        onProgress?.call(done, total);
      }
    } finally {
      await out.close();
    }
    hasher.close();
    final hash = await hasher.hash();
    return hash.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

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
  Future<String> importFile(
    String sourcePath,
    String fileName, {
    String? folderId,
    void Function(int done, int total)? onProgress,
  }) async {
    final id = _newId('doc');
    final stored = _fileFor(id);
    try {
      final sha256 = await _copyAndHash(File(sourcePath), stored, onProgress);
      await _db.insert('documents', {
        'id': id,
        'name': fileName,
        'file_name': fileName,
        'mime_type': mimeTypeFor(fileName),
        'size': await stored.length(),
        'folder_id': folderId,
        'search_text': normalizeForSearch(fileName),
        'sha256': sha256,
        'created_at': _now(),
      });
    } catch (_) {
      if (await stored.exists()) await stored.delete();
      rethrow;
    }
    _queueIndexing(id);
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

  // ── Tagging rules ─────────────────────────────────────────────────────────

  Future<List<PapraTaggingRule>> listTaggingRules() async => [
        for (final row in await _db.query('tagging_rules', orderBy: 'name COLLATE NOCASE'))
          PapraTaggingRule(
            id: row['id']! as String,
            name: row['name']! as String,
            description: row['description'] as String?,
            enabled: row['enabled'] == 1,
            conditionMatchMode: row['match_mode']! as String,
            conditions: [
              for (final c in jsonDecode(row['conditions']! as String) as List)
                PapraTaggingCondition.fromJson(Map<String, dynamic>.from(c as Map)),
            ],
            tagIds: List<String>.from(jsonDecode(row['tag_ids']! as String) as List),
          ),
      ];

  Future<void> createTaggingRule({
    required String name,
    String? description,
    required bool enabled,
    required String matchMode,
    required List<PapraTaggingCondition> conditions,
    required List<String> tagIds,
  }) =>
      _db.insert('tagging_rules', {
        'id': _newId('tr'),
        'name': name,
        'description': description,
        'enabled': enabled ? 1 : 0,
        'match_mode': matchMode,
        'conditions': jsonEncode([for (final c in conditions) c.toJson()]),
        'tag_ids': jsonEncode(tagIds),
      });

  Future<void> updateTaggingRule(
    String id, {
    String? name,
    String? description,
    bool? enabled,
    String? matchMode,
    List<PapraTaggingCondition>? conditions,
    List<String>? tagIds,
  }) async {
    final values = <String, Object?>{
      'name': ?name,
      'description': ?description,
      if (enabled != null) 'enabled': enabled ? 1 : 0,
      'match_mode': ?matchMode,
      if (conditions != null) 'conditions': jsonEncode([for (final c in conditions) c.toJson()]),
      if (tagIds != null) 'tag_ids': jsonEncode(tagIds),
    };
    if (values.isEmpty) return;
    await _db.update('tagging_rules', values, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> deleteTaggingRule(String id) =>
      _db.delete('tagging_rules', where: 'id = ?', whereArgs: [id]);

  Future<void> applyRuleToExisting(String ruleId) async {
    final rule = (await listTaggingRules()).firstWhere((r) => r.id == ruleId);
    final rows = await _db.query('documents',
        columns: ['id', 'name', 'content'], where: 'deleted_at IS NULL');
    for (final row in rows) {
      await _applyRule(
          rule, row['id']! as String, row['name']! as String, row['content']! as String);
    }
  }

  Future<void> _applyRule(PapraTaggingRule rule, String id, String name, String content) async {
    if (!ruleMatches(rule, name: name, content: content)) return;
    final existing = {for (final tag in await listTags()) tag.id};
    for (final tagId in rule.tagIds) {
      if (existing.contains(tagId)) await addTag(id, tagId);
    }
  }

  // ── Backup ────────────────────────────────────────────────────────────────

  List<String> _folderPath(String? id, Map<String, PapraFolder> folders) {
    final path = <String>[];
    for (var f = folders[id]; f != null; f = folders[f.parentId]) {
      path.insert(0, f.name);
    }
    return path;
  }

  /// The whole library, trash included, encrypted with [hexKek] into [output].
  ///
  /// Trashed documents go under their own `trash` key, so servers and the
  /// read-only backup browser don't show them as live documents.
  Future<void> exportBackup(
    String hexKek,
    String output, {
    void Function(double fraction)? onProgress,
  }) async {
    await idle;
    final folders = {for (final f in await listFolders()) f.id: f};
    final tags = {for (final t in await listTags()) t.id: t};
    final rows = await _db.query('documents');
    final byId = {for (final row in rows) row['id']! as String: row};
    final files = <String, String>{};
    final documents = <Map<String, dynamic>>[];
    final trash = <Map<String, dynamic>>[];
    for (final document in await _toDocuments(rows)) {
      final row = byId[document.id]!;
      final fileName = row['file_name']! as String;
      var safe = fileName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
      if (safe.length > 50) safe = safe.substring(safe.length - 50);
      files['files/${document.id}-${safe.replaceAll('..', '_')}'] = _fileFor(document.id).path;
      (document.isDeleted ? trash : documents).add({
        'id': document.id,
        'name': document.name,
        'originalName': fileName,
        'mimeType': document.mimeType,
        'originalSize': document.size,
        'originalSha256Hash': row['sha256'],
        'createdAt': document.createdAt,
        'deletedAt': ?document.deletedAt,
        'content': document.content,
        'folderPath': _folderPath(document.folderId, folders),
        'tags': [for (final t in document.tags) t.toJson()],
      });
    }
    await writeBackup(
      hexKek: hexKek,
      output: output,
      onProgress: onProgress,
      files: files,
      manifest: {
        'schemaVersion': 1,
        'organizationId': 'local',
        'createdAt': _now(),
        'documents': documents,
        'trash': trash,
        'folders': [for (final f in folders.values) _folderPath(f.id, folders)],
        'taggingRules': [
          for (final r in await listTaggingRules())
            {
              'name': r.name,
              'description': r.description,
              'enabled': r.enabled,
              'conditionMatchMode': r.conditionMatchMode,
              'conditions': [for (final c in r.conditions) c.toJson()],
              'tags': [for (final id in r.tagIds) ?tags[id]?.name],
            },
        ],
      },
    );
  }

  Future<String?> _ensureFolderPath(List<String> names) async {
    String? parent;
    for (final name in names) {
      final folders = await listFolders();
      final match = folders.where((f) => f.parentId == parent && f.name == name);
      if (match.isNotEmpty) {
        parent = match.first.id;
      } else {
        final id = _newId('fld');
        await _db.insert('folders',
            {'id': id, 'name': name, 'parent_id': parent, 'created_at': _now()});
        parent = id;
      }
    }
    return parent;
  }

  Future<String> _ensureTag(String name, String color, String? description) async {
    final match = (await listTags()).where((t) => t.name == name);
    if (match.isNotEmpty) return match.first.id;
    final id = _newId('tag');
    await _db.insert(
        'tags', {'id': id, 'name': name, 'color': color, 'description': description});
    return id;
  }

  /// Merges an extracted backup (from this app or the server) into the
  /// library. Documents whose exact content is already here are skipped.
  Future<({int imported, int skipped})> importExtractedBackup(
    Map<String, dynamic> manifest,
    Directory extracted, {
    void Function(double fraction)? onProgress,
  }) async {
    final filesDir = Directory(p.join(extracted.path, 'files'));
    final files = await filesDir.list().where((e) => e is File).cast<File>().toList();
    var imported = 0;
    var skipped = 0;

    for (final path in manifest['folders'] as List? ?? const []) {
      await _ensureFolderPath(List<String>.from(path as List));
    }
    final entries = [
      ...manifest['documents'] as List? ?? const [],
      ...manifest['trash'] as List? ?? const [],
    ];
    var seen = 0;
    for (final raw in entries) {
      onProgress?.call(seen++ / entries.length);
      final entry = Map<String, dynamic>.from(raw as Map);
      final matches = files.where((f) => p.basename(f.path).startsWith('${entry['id']}-'));
      if (matches.isEmpty) {
        skipped++;
        continue;
      }
      final file = matches.first;
      final hash = await _hashOf(file);
      // A live document is restored even if a copy sits in the trash; a
      // trashed one is skipped if any copy exists.
      final deletedAt = entry['deletedAt'] as String?;
      final duplicate = await _db.query('documents',
          columns: ['id'],
          where: deletedAt == null ? 'sha256 = ? AND deleted_at IS NULL' : 'sha256 = ?',
          whereArgs: [hash]);
      if (duplicate.isNotEmpty) {
        skipped++;
        continue;
      }
      final name = entry['name'] as String? ?? p.basename(file.path);
      final fileName = entry['originalName'] as String? ?? name;
      final content = entry['content'] as String? ?? '';
      final id = _newId('doc');
      final folderId =
          await _ensureFolderPath(List<String>.from(entry['folderPath'] as List? ?? const []));
      // Moving avoids a second copy of a large library on disk.
      try {
        await file.rename(_fileFor(id).path);
      } on FileSystemException {
        await file.copy(_fileFor(id).path);
      }
      await _db.insert('documents', {
        'id': id,
        'name': name,
        'file_name': fileName,
        'mime_type': entry['mimeType'] as String? ?? mimeTypeFor(fileName),
        'size': await _fileFor(id).length(),
        'folder_id': folderId,
        'content': content,
        'search_text': normalizeForSearch('$name\n$content'),
        'sha256': hash,
        'created_at': entry['createdAt'] as String? ?? _now(),
        'deleted_at': deletedAt,
      });
      for (final t in entry['tags'] as List? ?? const []) {
        final tag = Map<String, dynamic>.from(t as Map);
        await addTag(
          id,
          await _ensureTag(tag['name'] as String, tag['color'] as String? ?? '#888888',
              tag['description'] as String?),
        );
      }
      _queueIndexing(id);
      imported++;
    }

    final existingRules = {for (final r in await listTaggingRules()) r.name};
    for (final raw in manifest['taggingRules'] as List? ?? const []) {
      final rule = Map<String, dynamic>.from(raw as Map);
      if (existingRules.contains(rule['name'])) continue;
      await createTaggingRule(
        name: rule['name'] as String,
        description: rule['description'] as String?,
        enabled: rule['enabled'] as bool? ?? true,
        matchMode: rule['conditionMatchMode'] as String? ?? 'all',
        conditions: [
          for (final c in rule['conditions'] as List? ?? const [])
            PapraTaggingCondition.fromJson(Map<String, dynamic>.from(c as Map)),
        ],
        tagIds: [
          for (final name in rule['tags'] as List? ?? const [])
            await _ensureTag(name as String, '#888888', null),
        ],
      );
    }
    return (imported: imported, skipped: skipped);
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
