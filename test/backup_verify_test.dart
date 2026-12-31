import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:papra_android/core/local/backup_verify.dart';

void main() {
  test('reports and removes files that differ or are missing', () async {
    final root = await Directory.systemTemp.createTemp('verify');
    addTearDown(() => root.delete(recursive: true));
    final files = await Directory('${root.path}/files').create();
    await File('${files.path}/doc_a-a.txt').writeAsString('abc');
    await File('${files.path}/doc_b-b.txt').writeAsString('changed');
    const abc = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
    final manifest = {
      'documents': [
        for (final id in ['a', 'b', 'c'])
          {'id': 'doc_$id', 'name': id, 'originalSha256Hash': abc},
      ],
    };

    expect(await damagedDocuments(manifest, root), ['b', 'c']);
    expect(File('${files.path}/doc_a-a.txt').existsSync(), isTrue);
    expect(File('${files.path}/doc_b-b.txt').existsSync(), isFalse);
  });
}
