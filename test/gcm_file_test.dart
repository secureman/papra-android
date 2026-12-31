import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papra_android/core/storage/gcm_file.dart';

/// Checks the streaming cipher against an independent AES-GCM with chunk
/// sizes that don't line up with the 16-byte block.
void main() {
  final key = Uint8List.fromList(List.generate(32, (i) => i));
  final iv = Uint8List.fromList(List.generate(12, (i) => 100 + i));

  Future<List<int>> stream(List<int> input, int chunkSize, {required bool encrypt}) async {
    final dir = await Directory.systemTemp.createTemp('gcm');
    final file = File('${dir.path}/out');
    final handle = file.openSync(mode: FileMode.write);
    try {
      final sink = GcmSink(handle, key: key, iv: iv, encrypt: encrypt);
      for (var i = 0; i < input.length; i += chunkSize) {
        final end = i + chunkSize < input.length ? i + chunkSize : input.length;
        sink.add(input.sublist(i, end));
      }
      sink.close();
      handle.closeSync();
      return await file.readAsBytes();
    } finally {
      await dir.delete(recursive: true);
    }
  }

  test('matches AES-GCM for any chunking', () async {
    for (final length in [0, 1, 15, 16, 17, 33, 5000]) {
      final clear = List.generate(length, (i) => i % 251);
      final box = await AesGcm.with256bits().encrypt(clear, secretKey: SecretKey(key), nonce: iv);
      final sealed = [...box.cipherText, ...box.mac.bytes];
      for (final chunkSize in [1, 7, 16, 31, 4096]) {
        expect(await stream(clear, chunkSize, encrypt: true), sealed);
        expect(await stream(sealed, chunkSize, encrypt: false), clear);
      }
    }
  });
}
