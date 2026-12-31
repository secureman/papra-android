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
      : _encrypt = encrypt,
        _cipher = GCMBlockCipher(AESEngine())
          ..init(encrypt, AEADParameters(KeyParameter(key), 128, iv, Uint8List(0)));

  final RandomAccessFile _out;
  final GCMBlockCipher _cipher;
  final bool _encrypt;

  /// Input not yet processed: a partial block, plus the tag when decrypting.
  var _pending = Uint8List(0);

  // Only whole blocks go through processBlock. pointycastle 4.0.0's
  // processBytes corrupts data when a call starts with a partly filled block.
  @override
  void add(List<int> chunk) {
    final input = Uint8List(_pending.length + chunk.length)
      ..setAll(0, _pending)
      ..setAll(_pending.length, chunk);
    final held = _encrypt ? 0 : 16;
    final whole = input.length <= held ? 0 : (input.length - held) ~/ 16 * 16;
    final output = Uint8List(whole);
    for (var offset = 0; offset < whole; offset += 16) {
      _cipher.processBlock(input, offset, output, offset);
    }
    _out.writeFromSync(output);
    _pending = input.sublist(whole);
  }

  @override
  void close() {
    final output = Uint8List(64);
    var length = _cipher.processBytes(_pending, 0, _pending.length, output, 0);
    length += _cipher.doFinal(output, length);
    _out.writeFromSync(output, 0, length);
  }
}
