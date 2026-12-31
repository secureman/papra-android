import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'backup_writer.dart';

enum BackupInterval {
  off(null),
  daily(Duration(days: 1)),
  weekly(Duration(days: 7));

  const BackupInterval(this.every);
  final Duration? every;
}

/// The backup key, where backups go and how often. Kept in the keystore.
class BackupSettings {
  const BackupSettings._();

  static const instance = BackupSettings._();
  static const _storage = FlutterSecureStorage();

  static const _key = 'local_backup_key';
  static const _uri = 'backup_destination_uri';
  static const _name = 'backup_destination_name';
  static const _interval = 'backup_interval';
  static const _lastSuccess = 'backup_last_success';
  static const _lastAttempt = 'backup_last_attempt';

  /// The key backups are encrypted with; made on first use.
  Future<String> key() async {
    var key = await _storage.read(key: _key);
    if (key == null) {
      key = generateBackupKey();
      await _storage.write(key: _key, value: key);
    }
    return key;
  }

  /// Older backups still need the old key. The next automatic check makes a
  /// new backup, because the last one no longer matches.
  Future<void> setKey(String key) async {
    await _storage.write(key: _key, value: key);
    await _storage.delete(key: _lastSuccess);
    await _storage.delete(key: _lastAttempt);
  }

  Future<({String uri, String name})?> destination() async {
    final uri = await _storage.read(key: _uri);
    if (uri == null) return null;
    return (uri: uri, name: await _storage.read(key: _name) ?? 'backup file');
  }

  Future<void> setDestination(String uri, String name) async {
    await _storage.write(key: _uri, value: uri);
    await _storage.write(key: _name, value: name);
    await _storage.delete(key: _lastSuccess);
    await _storage.delete(key: _lastAttempt);
  }

  Future<BackupInterval> interval() async {
    final name = await _storage.read(key: _interval);
    return BackupInterval.values.asNameMap()[name] ?? BackupInterval.off;
  }

  Future<void> setInterval(BackupInterval value) =>
      _storage.write(key: _interval, value: value.name);

  Future<DateTime?> lastSuccess() => _time(_lastSuccess);
  Future<DateTime?> lastAttempt() => _time(_lastAttempt);
  Future<void> setLastSuccess(DateTime time) => _setTime(_lastSuccess, time);
  Future<void> setLastAttempt(DateTime time) => _setTime(_lastAttempt, time);

  Future<DateTime?> _time(String key) async =>
      DateTime.tryParse(await _storage.read(key: key) ?? '');

  Future<void> _setTime(String key, DateTime time) =>
      _storage.write(key: key, value: time.toIso8601String());
}

/// Whether an automatic backup should run now.
bool backupDue({
  required BackupInterval interval,
  required DateTime now,
  required DateTime? lastSuccess,
  required DateTime? lastAttempt,
  required DateTime? libraryChanged,
}) {
  final every = interval.every;
  // An empty library never overwrites a backup.
  if (every == null || libraryChanged == null) return false;
  // Don't rebuild a large backup on every app switch after a failure.
  if (lastAttempt != null &&
      (lastSuccess == null || lastAttempt.isAfter(lastSuccess)) &&
      now.difference(lastAttempt) < const Duration(hours: 6)) {
    return false;
  }
  if (lastSuccess == null) return true;
  return now.difference(lastSuccess) >= every && libraryChanged.isAfter(lastSuccess);
}
