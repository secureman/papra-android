import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../storage/gcm_file.dart';

/// Writes [output] in the server's `.papra-backup` layout, streaming every
/// file through gzip and AES-GCM so memory use doesn't grow with the library.
Future<void> writeBackup({
  required Map<String, dynamic> manifest,
  required Map<String, String> files,
  required String hexKek,
  required String output,
  void Function(double fraction)? onProgress,
}) async {
  final aes = AesGcm.with256bits();
  final dek = await (await aes.newSecretKey()).extractBytes();
  final kek = SecretKey([
    for (var i = 0; i < 64; i += 2) int.parse(hexKek.substring(i, i + 2), radix: 16),
  ]);
  final wrapped = await aes.encrypt(dek, secretKey: kek);
  final wrappedKey = utf8.encode(
    base64Encode([...wrapped.nonce, ...wrapped.mac.bytes, ...wrapped.cipherText]),
  );
  final random = Random.secure();
  final iv = Uint8List.fromList(List.generate(12, (_) => random.nextInt(256)));
  final port = ReceivePort();
  final subscription = port.listen((message) => onProgress?.call(message as double));
  try {
    await _inIsolate(output, wrappedKey, Uint8List.fromList(dek), iv, jsonEncode(manifest), files,
        port.sendPort);
  } finally {
    await subscription.cancel();
    port.close();
  }
}

/// Top-level so the isolate closure captures nothing but these values.
Future<void> _inIsolate(String output, Uint8List wrappedKey, Uint8List dek, Uint8List iv,
        String manifest, Map<String, String> files, SendPort progress) =>
    Isolate.run(() => _write(output, wrappedKey, dek, iv, manifest, files, progress));

void _write(String output, Uint8List wrappedKey, Uint8List dek, Uint8List iv, String manifest,
    Map<String, String> files, SendPort progress) {
  final total = files.values.fold<int>(0, (sum, path) => sum + File(path).lengthSync());
  var done = 0;
  var lastPercent = -1;
  final out = File(output).openSync(mode: FileMode.write);
  try {
    out.writeFromSync((ByteData(4)..setUint32(0, wrappedKey.length)).buffer.asUint8List());
    out.writeFromSync(wrappedKey);
    out.writeFromSync(iv);
    final encrypted = GcmSink(out, key: dek, iv: iv, encrypt: true);
    final tar = GZipCodec(level: 1).encoder.startChunkedConversion(encrypted);

    void pad(int size) => tar.add(Uint8List((512 - size % 512) % 512));

    final manifestBytes = utf8.encode(manifest);
    tar.add(_tarHeader('manifest.json', manifestBytes.length));
    tar.add(manifestBytes);
    pad(manifestBytes.length);

    for (final entry in files.entries) {
      final source = File(entry.value).openSync();
      try {
        final size = source.lengthSync();
        tar.add(_tarHeader(entry.key, size));
        var left = size;
        while (left > 0) {
          final chunk = source.readSync(min(left, 64 * 1024));
          if (chunk.isEmpty) throw const FileSystemException('A file changed during backup.');
          tar.add(chunk);
          left -= chunk.length;
          done += chunk.length;
          final percent = total == 0 ? 100 : done * 100 ~/ total;
          if (percent != lastPercent) {
            lastPercent = percent;
            progress.send(percent / 100);
          }
        }
        pad(size);
      } finally {
        source.closeSync();
      }
    }
    tar.add(Uint8List(1024));
    tar.close(); // flushes gzip, then writes the authentication tag
  } finally {
    out.closeSync();
  }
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
