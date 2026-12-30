import 'package:sqflite/sqflite.dart';

/// Schema of the on-device library.
Future<Database> openLocalDatabase(String path, {DatabaseFactory? factory}) {
  return (factory ?? databaseFactory).openDatabase(
    path,
    options: OpenDatabaseOptions(
      version: 1,
      onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE folders (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            parent_id TEXT REFERENCES folders(id) ON DELETE CASCADE,
            created_at TEXT NOT NULL
          )''');
        await db.execute('''
          CREATE TABLE documents (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            file_name TEXT NOT NULL,
            mime_type TEXT NOT NULL,
            size INTEGER NOT NULL,
            folder_id TEXT REFERENCES folders(id) ON DELETE SET NULL,
            content TEXT NOT NULL DEFAULT '',
            search_text TEXT NOT NULL,
            created_at TEXT NOT NULL,
            updated_at TEXT,
            deleted_at TEXT,
            sha256 TEXT NOT NULL,
            indexed INTEGER NOT NULL DEFAULT 0
          )''');
        await db.execute('''
          CREATE TABLE tagging_rules (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            description TEXT,
            enabled INTEGER NOT NULL,
            match_mode TEXT NOT NULL,
            conditions TEXT NOT NULL,
            tag_ids TEXT NOT NULL
          )''');
        await db.execute('''
          CREATE TABLE tags (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL UNIQUE,
            color TEXT NOT NULL,
            description TEXT
          )''');
        await db.execute('''
          CREATE TABLE document_tags (
            document_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
            tag_id TEXT NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
            PRIMARY KEY (document_id, tag_id)
          )''');
      },
    ),
  );
}
