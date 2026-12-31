import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// Incremental AES-256-GCM that writes to a file as data arrives.
///
/// package:cryptography buffers the whole message, and pointycastle's GCM mode
/// is very slow (bit-by-bit GHASH) and corrupts unaligned input. So this uses
/// only pointycastle's AES block cipher and does CTR and table-driven GHASH
/// itself.
///
/// Encrypting appends the tag on [close]; decrypting expects the tag as the
/// last 16 bytes fed in, and [close] throws if it doesn't match.
class GcmSink extends ByteConversionSinkBase {
  GcmSink(this._out, {required Uint8List key, required Uint8List iv, required bool encrypt})
      : assert(iv.length == 12),
        _encrypt = encrypt,
        _aes = AESEngine()..init(true, KeyParameter(key)) {
    final h = Uint8List(16);
    _aes.processBlock(h, 0, h, 0);
    _buildTables(ByteData.sublistView(h));
    _counter.setAll(0, iv);
    _counter[15] = 1;
    _aes.processBlock(_counter, 0, _tagMask, 0);
  }

  final RandomAccessFile _out;
  final bool _encrypt;
  final AESEngine _aes;

  final _counter = Uint8List(16);
  late final _counterView = ByteData.sublistView(_counter);
  var _blockNumber = 1;
  final _keystream = Uint8List(16);
  final _tagMask = Uint8List(16);
  final _cipher = Uint8List(16);
  late final _cipherView = ByteData.sublistView(_cipher);

  // GHASH state and the product of H with every byte value.
  var _yHigh = 0;
  var _yLow = 0;
  var _length = 0;
  final _tableHigh = Int64List(256);
  final _tableLow = Int64List(256);
  final _reduce = Int64List(256);

  /// Input not yet processed: a partial block, plus the tag when decrypting.
  var _pending = Uint8List(0);

  void _buildTables(ByteData h) {
    var high = h.getInt64(0);
    var low = h.getInt64(8);
    for (var i = 128; i > 0; i >>= 1) {
      _tableHigh[i] = high;
      _tableLow[i] = low;
      final carry = low & 1;
      low = (low >>> 1) | (high << 63);
      high = high >>> 1;
      if (carry != 0) high ^= 0xE1 << 56;
    }
    for (var i = 2; i < 256; i <<= 1) {
      for (var j = 1; j < i; j++) {
        _tableHigh[i + j] = _tableHigh[i] ^ _tableHigh[j];
        _tableLow[i + j] = _tableLow[i] ^ _tableLow[j];
      }
    }
    // What falls off the end when a value is shifted by one byte.
    for (var i = 0; i < 256; i++) {
      var high = 0;
      var low = i;
      for (var bit = 0; bit < 8; bit++) {
        final carry = low & 1;
        low = (low >>> 1) | (high << 63);
        high = high >>> 1;
        if (carry != 0) high ^= 0xE1 << 56;
      }
      _reduce[i] = high;
    }
  }

  /// y = (y ^ block) · H
  void _hash(int blockHigh, int blockLow) {
    final xHigh = _yHigh ^ blockHigh;
    final xLow = _yLow ^ blockLow;
    var high = 0;
    var low = 0;
    for (var i = 0; i < 16; i++) {
      final byte = i < 8 ? (xLow >>> (i * 8)) & 0xff : (xHigh >>> ((i - 8) * 8)) & 0xff;
      final dropped = low & 0xff;
      low = (low >>> 8) | (high << 56);
      high = (high >>> 8) ^ _reduce[dropped];
      high ^= _tableHigh[byte];
      low ^= _tableLow[byte];
    }
    _yHigh = high;
    _yLow = low;
  }

  /// Encrypts or decrypts [count] (≤ 16) bytes and hashes the ciphertext.
  void _block(Uint8List input, int offset, Uint8List output, int count) {
    _counterView.setUint32(12, ++_blockNumber);
    _aes.processBlock(_counter, 0, _keystream, 0);

    if (count < 16) _cipher.fillRange(0, 16, 0);
    for (var i = 0; i < count; i++) {
      final byte = input[offset + i];
      final converted = byte ^ _keystream[i];
      output[offset + i] = converted;
      _cipher[i] = _encrypt ? converted : byte;
    }
    _hash(_cipherView.getInt64(0), _cipherView.getInt64(8));
    _length += count;
  }

  @override
  void add(List<int> chunk) {
    final input = Uint8List(_pending.length + chunk.length)
      ..setAll(0, _pending)
      ..setAll(_pending.length, chunk);
    final held = _encrypt ? 0 : 16;
    final whole = input.length <= held ? 0 : (input.length - held) ~/ 16 * 16;
    final output = Uint8List(whole);
    for (var offset = 0; offset < whole; offset += 16) {
      _block(input, offset, output, 16);
    }
    _out.writeFromSync(output);
    _pending = input.sublist(whole);
  }

  @override
  void close() {
    final rest = _encrypt ? _pending.length : _pending.length - 16;
    if (rest < 0) throw StateError('Ciphertext is shorter than its tag.');
    final output = Uint8List(rest);
    for (var offset = 0; offset < rest; offset += 16) {
      final count = rest - offset < 16 ? rest - offset : 16;
      _block(_pending, offset, output, count);
    }
    _out.writeFromSync(output);

    _hash(0, _length * 8);
    final tag = Uint8List(16);
    ByteData.sublistView(tag)
      ..setInt64(0, _yHigh)
      ..setInt64(8, _yLow);
    var difference = 0;
    for (var i = 0; i < 16; i++) {
      tag[i] ^= _tagMask[i];
      if (!_encrypt) difference |= tag[i] ^ _pending[rest + i];
    }
    if (_encrypt) {
      _out.writeFromSync(tag);
    } else if (difference != 0) {
      throw StateError('Authentication tag check failed.');
    }
  }
}
