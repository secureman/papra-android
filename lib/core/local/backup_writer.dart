import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Writes archives in the server's `.papra-backup` layout, so that
/// `extractBackupToDirectory` can read them back.
Future<Uint8List> buildBackup({
  required Map<String, dynamic> manifest,
  required Map<String, String> files,
  required String hexKek,
}) async {
  final tar = BytesBuilder(copy: false);
  void addEntry(String name, List<int> content) {
    tar.add(_tarHeader(name, content.length));
    tar.add(content);
    tar.add(Uint8List((512 - content.length % 512) % 512));
  }

  addEntry('manifest.json', utf8.encode(jsonEncode(manifest)));
  for (final entry in files.entries) {
    addEntry(entry.key, await File(entry.value).readAsBytes());
  }
  tar.add(Uint8List(1024));

  final aes = AesGcm.with256bits();
  final dek = await aes.newSecretKey();
  final payload = await aes.encrypt(GZipCodec().encode(tar.takeBytes()), secretKey: dek);
  final kek = SecretKey([
    for (var i = 0; i < 64; i += 2) int.parse(hexKek.substring(i, i + 2), radix: 16),
  ]);
  final wrapped = await aes.encrypt(await dek.extractBytes(), secretKey: kek);
  final key = utf8.encode(
    base64Encode([...wrapped.nonce, ...wrapped.mac.bytes, ...wrapped.cipherText]),
  );

  final out = BytesBuilder(copy: false)
    ..add((ByteData(4)..setUint32(0, key.length)).buffer.asUint8List())
    ..add(key)
    ..add(payload.nonce)
    ..add(payload.cipherText)
    ..add(payload.mac.bytes);
  return out.takeBytes();
}

/// A new random 256-bit backup key as 64 hex characters.
String generateBackupKey() {
  final random = Random.secure();
  return List.generate(32, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}

Uint8List _tarHeader(String name, int size) {
  final header = Uint8List(512);
  void put(int offset, String value) =>
      header.setRange(offset, offset + value.length, ascii.encode(value));
  String octal(int value, int width) => value.toRadixString(8).padLeft(width, '0');

  put(0, name);
  put(100, '0000644');
  put(108, '0000000');
  put(116, '0000000');
  put(124, octal(size, 11));
  put(136, octal(DateTime.now().millisecondsSinceEpoch ~/ 1000, 11));
  put(148, '        ');
  put(156, '0');
  put(257, 'ustar');
  put(263, '00');
  final checksum = header.fold<int>(0, (sum, byte) => sum + byte);
  put(148, '${octal(checksum, 6)}\u0000 ');
  return header;
}
