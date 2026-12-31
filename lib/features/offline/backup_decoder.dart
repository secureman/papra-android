import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../../core/storage/gcm_file.dart';

/// Decodes Papra `.papra-backup` archives entirely on-device.
///
/// The archive layout matches the fork's server-side packager
/// (`backups.packager.service.ts` + `backups.encryption.service.ts`):
///
///   envelope  = [4-byte big-endian wrappedKeyLength][wrappedKey utf8][encrypted payload]
///   wrappedKey= base64(IV(12) | GCM tag(16) | AES-256-GCM(DEK))   — DEK wrapped with BACKUPS_KEK
///   payload   = IV(12) | AES-256-GCM(tar.gz) | GCM tag(16)        — tag last (streamed layout)
///              OR the legacy IV(12) | GCM tag(16) | AES-256-GCM(tar.gz) for older backups
///   tar.gz    = `manifest.json` + `files/<documentId>-<originalName>` entries
///
/// All heavy work runs inside a background isolate so the UI stays responsive;
/// progress is reported through a [SendPort] as `('stage', message)` frames.
class BackupDecodingException implements Exception {
  const BackupDecodingException(this.message);

  final String message;

  @override
  String toString() => message;
}

typedef ImportProgress = void Function(String stage);

/// Imports [sourcePath] into [targetDir] (which is created; must be empty or
/// nonexistent). Returns the parsed manifest map. Throws
/// [BackupDecodingException] with a user-facing message on any failure.
Future<Map<String, dynamic>> extractBackupToDirectory({
  required String sourcePath,
  required String hexKek,
  required String targetDir,
  ImportProgress? onStage,
  void Function(double fraction)? onProgress,
}) async {
  final port = ReceivePort();
  final result = Completer<Map<String, dynamic>>();
  Isolate? isolate;

  void fail(String message) {
    if (!result.isCompleted) {
      result.completeError(BackupDecodingException(message));
    }
  }

  late final StreamSubscription<dynamic> subscription;
  subscription = port.listen(
    (message) {
      if (message is Map) {
        // Success frame: {'manifest': …} sent by [_importIsolateEntry].
        subscription.cancel();
        if (!result.isCompleted) {
          final inner = message['manifest'];
          if (inner is Map) {
            result.complete(Map<String, dynamic>.from(inner));
          } else {
            fail('The backup could not be read.');
          }
        }
        return;
      }
      if (message is List && message.length >= 2) {
        switch (message[0]) {
          case 'stage':
            onStage?.call(message[1] as String);
          case 'progress':
            onProgress?.call(message[1] as double);
          case 'error':
            subscription.cancel();
            fail(message[1] as String);
        }
      }
    },
    onError: (Object error) => fail('Something went wrong while reading the backup.'),
    onDone: () => fail('The backup could not be read.'),
    cancelOnError: true,
  );

  try {
    isolate = await Isolate.spawn(
      _importIsolateEntry,
      _ImportArgs(
        sourcePath: sourcePath,
        hexKek: hexKek,
        targetDir: targetDir,
        port: port.sendPort,
      ),
      errorsAreFatal: true,
    );
    // Generous ceiling so a wedged isolate can never leave the import dialog
    // spinning forever; real imports finish far below this.
    return await result.future.timeout(const Duration(hours: 1));
  } on TimeoutException {
    throw const BackupDecodingException('Reading the backup took too long.');
  } on BackupDecodingException {
    rethrow;
  } catch (_) {
    throw const BackupDecodingException('Something went wrong while reading the backup.');
  } finally {
    port.close();
    isolate?.kill(priority: Isolate.immediate);
  }
}

class _ImportArgs {
  const _ImportArgs({
    required this.sourcePath,
    required this.hexKek,
    required this.targetDir,
    required this.port,
  });

  final String sourcePath;
  final String hexKek;
  final String targetDir;
  final SendPort port;
}

Future<void> _importIsolateEntry(_ImportArgs args) async {
  File? compressed;
  try {
    args.port.send(const ['stage', 'Reading file…']);
    final source = File(args.sourcePath).openSync();
    try {
      final length = source.lengthSync();
      final wrappedKey = _readWrappedKey(source, length);
      final payloadStart = source.positionSync();
      if (length - payloadStart < _ivLength + _tagLength) {
        throw const BackupDecodingException('The backup payload is truncated.');
      }

      args.port.send(const ['stage', 'Decrypting…']);
      final targetDir = Directory(args.targetDir);
      await targetDir.create(recursive: true);
      compressed = File('${targetDir.path}/payload.tmp');
      try {
        final dek = await _unwrapDek(wrappedKey: wrappedKey, hexKek: args.hexKek);
        _decryptPayload(source, payloadStart, length, dek, compressed, _reporter(args.port));
      } on FileSystemException {
        throw const BackupDecodingException('Not enough space to open this backup.');
      } catch (_) {
        throw const BackupDecodingException(
          'Decryption failed. Check that this is the server key (BACKUPS_KEK) '
          'and that the backup file is complete.',
        );
      }
    } finally {
      source.closeSync();
    }

    args.port.send(const ['stage', 'Extracting files…']);
    final manifest = _extractTar(compressed, Directory(args.targetDir), _reporter(args.port));
    if (manifest == null) {
      throw const BackupDecodingException('This archive is missing its manifest and cannot be opened.');
    }

    // Delete before reporting success: the isolate is killed right after.
    compressed.deleteSync();

    args.port.send({'manifest': manifest});
  } on BackupDecodingException catch (e) {
    args.port.send(['error', e.message]);
  } catch (_) {
    args.port.send(const ['error', 'Something went wrong while reading the backup.']);
  } finally {
    if (compressed != null && compressed.existsSync()) compressed.deleteSync();
  }
}

/// Sends progress to the caller, at most once per percent.
void Function(double) _reporter(SendPort port) {
  var last = -1;
  return (fraction) {
    final percent = (fraction * 100).floor();
    if (percent == last) return;
    last = percent;
    port.send(['progress', fraction]);
  };
}

/// Reads `[4-byte length][wrappedKey]`, leaving [source] at the payload.
String _readWrappedKey(RandomAccessFile source, int length) {
  if (length < 4) throw const BackupDecodingException('This file is not a Papra backup.');
  final keyLength = ByteData.sublistView(source.readSync(4)).getUint32(0, Endian.big);
  if (keyLength == 0 || keyLength > 4096 || keyLength > length - 4) {
    throw const BackupDecodingException('This file is not a Papra backup.');
  }
  try {
    return utf8.decode(source.readSync(keyLength));
  } catch (_) {
    throw const BackupDecodingException('This file is not a Papra backup.');
  }
}

Uint8List _hexToBytes(String hex) {
  final clean = hex.replaceAll(RegExp(r'[^0-9a-fA-F]'), '');
  if (clean.isEmpty || clean.length.isOdd) {
    throw const BackupDecodingException('The server key must be a hex string.');
  }
  final out = Uint8List(clean.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

const int _ivLength = 12;
const int _tagLength = 16;
const int _chunkSize = 64 * 1024;

final AesGcm _aesGcm = AesGcm.with256bits();

/// Reverses `wrapWithKek`: base64 → IV | tag | ciphertext, decrypted with the
/// server-wide KEK to recover the per-backup data key.
Future<Uint8List> _unwrapDek({required String wrappedKey, required String hexKek}) async {
  final data = base64Decode(wrappedKey);
  final clear = await _aesGcm.decrypt(
    SecretBox(
      data.sublist(_ivLength + _tagLength),
      nonce: data.sublist(0, _ivLength),
      mac: Mac(data.sublist(_ivLength, _ivLength + _tagLength)),
    ),
    secretKey: SecretKey(_hexToBytes(hexKek)),
  );
  return Uint8List.fromList(clear);
}

/// Streams the decrypted payload into [output]. Two layouts have existed:
///   - current: [iv][ciphertext][tag]
///   - legacy : [iv][tag][ciphertext]
/// The GCM tag check picks whichever one the file actually uses.
void _decryptPayload(
  RandomAccessFile source,
  int start,
  int end,
  Uint8List key,
  File output,
  void Function(double) report,
) {
  source.setPositionSync(start);
  final iv = source.readSync(_ivLength);

  void attempt({required bool legacy}) {
    final out = output.openSync(mode: FileMode.write);
    try {
      final sink = GcmSink(out, key: key, iv: iv, encrypt: false);
      source.setPositionSync(start + _ivLength);
      final tag = legacy ? source.readSync(_tagLength) : null;
      var left = end - source.positionSync();
      while (left > 0) {
        final chunk = source.readSync(left < _chunkSize ? left : _chunkSize);
        if (chunk.isEmpty) break;
        sink.add(chunk);
        left -= chunk.length;
        report(1 - left / (end - start));
      }
      if (tag != null) sink.add(tag);
      sink.close();
    } finally {
      out.closeSync();
    }
  }

  try {
    attempt(legacy: false);
  } on FileSystemException {
    rethrow;
  } catch (_) {
    attempt(legacy: true);
  }
}

const int _blockSize = 512;

/// Streams the ustar archive to disk: every `files/…` entry lands in
/// [targetDir]/files and the parsed `manifest.json` is returned (or null).
Map<String, dynamic>? _extractTar(
    File tarGz, Directory targetDir, void Function(double) report) {
  final filesDir = Directory('${targetDir.path}/files');
  filesDir.createSync(recursive: true);
  final tar = _TarSink(filesDir);
  final source = tarGz.openSync();
  try {
    final decoder = gzip.decoder.startChunkedConversion(tar);
    while (true) {
      final chunk = source.readSync(_chunkSize);
      if (chunk.isEmpty) break;
      decoder.add(chunk);
      report(source.positionSync() / source.lengthSync());
    }
    decoder.close();
  } on BackupDecodingException {
    rethrow;
  } on FileSystemException {
    throw const BackupDecodingException('Not enough space to open this backup.');
  } catch (_) {
    throw const BackupDecodingException('The backup archive is corrupted.');
  } finally {
    source.closeSync();
    tar.close();
  }

  if (tar.extracted == 0 && tar.manifest == null) {
    throw const BackupDecodingException('No documents were found in this backup.');
  }
  return tar.manifest;
}

/// Minimal ustar reader fed in arbitrary chunks: flat regular-file entries,
/// name + optional prefix fields, a zero block at the end.
class _TarSink extends ByteConversionSinkBase {
  _TarSink(this.filesDir);

  final Directory filesDir;
  Map<String, dynamic>? manifest;
  int extracted = 0;

  final _header = Uint8List(_blockSize);
  var _headerLength = 0;
  var _remaining = 0;
  var _padding = 0;
  var _done = false;
  RandomAccessFile? _file;
  BytesBuilder? _manifestBytes;

  @override
  void add(List<int> chunk) {
    var offset = 0;
    while (offset < chunk.length && !_done) {
      final available = chunk.length - offset;
      if (_remaining > 0) {
        final n = available < _remaining ? available : _remaining;
        _file?.writeFromSync(chunk, offset, offset + n);
        _manifestBytes?.add(chunk.sublist(offset, offset + n));
        _remaining -= n;
        offset += n;
        if (_remaining == 0) _finishEntry();
      } else if (_padding > 0) {
        final n = available < _padding ? available : _padding;
        _padding -= n;
        offset += n;
      } else {
        final needed = _blockSize - _headerLength;
        final n = available < needed ? available : needed;
        _header.setRange(_headerLength, _headerLength + n, chunk, offset);
        _headerLength += n;
        offset += n;
        if (_headerLength == _blockSize) _startEntry();
      }
    }
  }

  void _startEntry() {
    _headerLength = 0;
    if (_header.every((byte) => byte == 0)) {
      _done = true;
      return;
    }
    final nameField = _tarString(_header, 0, 100);
    final prefixField = _tarString(_header, 345, 155);
    final name = prefixField.isEmpty ? nameField : '$prefixField/$nameField';
    final size = _tarOctal(ByteData.sublistView(_header), 124, 12);
    _remaining = size;
    _padding = (_blockSize - size % _blockSize) % _blockSize;

    if (name == 'manifest.json') {
      _manifestBytes = BytesBuilder();
    } else if (name.startsWith('files/') && size > 0) {
      // Entry names are sanitized server-side ([\w.-]); still guard against
      // traversal before writing to disk.
      final relative = name.substring('files/'.length).replaceAll('\\', '_').replaceAll('/', '_');
      if (relative.isNotEmpty && !relative.contains('..')) {
        _file = File('${filesDir.path}/$relative').openSync(mode: FileMode.write);
      }
    }
    if (size == 0) _finishEntry();
  }

  void _finishEntry() {
    if (_file != null) {
      _file!.closeSync();
      _file = null;
      extracted++;
    }
    final bytes = _manifestBytes;
    if (bytes != null) {
      _manifestBytes = null;
      try {
        final decoded = jsonDecode(utf8.decode(bytes.takeBytes()));
        if (decoded is Map<String, dynamic>) manifest = decoded;
      } catch (_) {
        throw const BackupDecodingException('The backup manifest is corrupted.');
      }
    }
  }

  @override
  void close() {
    _file?.closeSync();
    _file = null;
  }
}

String _tarString(Uint8List tar, int offset, int length) {
  var end = offset;
  final limit = offset + length;
  while (end < limit && tar[end] != 0) {
    end++;
  }
  return utf8.decode(tar.sublist(offset, end), allowMalformed: true).trim();
}

int _tarOctal(ByteData data, int offset, int length) {
  var value = 0;
  for (var i = 0; i < length; i++) {
    final byte = data.getUint8(offset + i);
    if (byte == 0 || byte == 0x20) break;
    if (byte < 0x30 || byte > 0x37) break;
    value = value * 8 + (byte - 0x30);
  }
  return value;
}
