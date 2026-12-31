import 'dart:io';

import 'package:cryptography/cryptography.dart';

/// Compares every file of an extracted backup with the SHA-256 recorded in its
/// manifest. Returns the names of the documents that are missing or differ.
/// Damaged files are deleted so that they can't be imported.
Future<List<String>> damagedDocuments(
  Map<String, dynamic> manifest,
  Directory extracted, {
  void Function(double fraction)? onProgress,
}) async {
  final filesDir = Directory('${extracted.path}/files');
  final byId = <String, File>{};
  if (await filesDir.exists()) {
    await for (final entry in filesDir.list()) {
      // Stored as `<id>-<name>`; ids have no dashes.
      if (entry is File) byId[entry.uri.pathSegments.last.split('-').first] = entry;
    }
  }
  final documents = [
    ...manifest['documents'] as List? ?? const [],
    ...manifest['trash'] as List? ?? const [],
  ];
  final damaged = <String>[];
  var seen = 0;
  for (final raw in documents) {
    onProgress?.call(seen++ / documents.length);
    final entry = raw as Map;
    final file = byId['${entry['id']}'];
    final expected = entry['originalSha256Hash'] as String?;
    if (file != null && expected == null) continue;
    if (file != null && await _sha256(file) == expected!.toLowerCase()) continue;
    damaged.add('${entry['name'] ?? entry['id']}');
    if (file != null) await file.delete();
  }
  return damaged;
}

Future<String> _sha256(File file) async {
  final sink = Sha256().newHashSink();
  await for (final chunk in file.openRead()) {
    sink.add(chunk);
  }
  sink.close();
  final hash = await sink.hash();
  return hash.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}
