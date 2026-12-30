import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// Incremental AES-256-GCM that writes to a file as data arrives.
///
/// package:cryptography's AES-GCM buffers the whole message, hence
/// pointycastle here. Encrypting appends the tag on [close]; decrypting expects
/// the tag as the last 16 bytes fed in, and [close] throws if it doesn't match.
class GcmSink extends ByteConversionSinkBase {
  GcmSink(this._out, {required Uint8List key, required Uint8List iv, required bool encrypt})
      : _cipher = GCMBlockCipher(AESEngine())
          ..init(encrypt, AEADParameters(KeyParameter(key), 128, iv, Uint8List(0)));

  final RandomAccessFile _out;
  final GCMBlockCipher _cipher;

  @override
  void add(List<int> chunk) {
    final input = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
    final output = Uint8List(input.length + 64);
    final length = _cipher.processBytes(input, 0, input.length, output, 0);
    _out.writeFromSync(output, 0, length);
  }

  @override
  void close() {
    final output = Uint8List(64);
    final length = _cipher.doFinal(output, 0);
    _out.writeFromSync(output, 0, length);
  }
}
