import 'package:flutter_test/flutter_test.dart';
import 'package:papra_android/core/local/backup_settings.dart';

void main() {
  final now = DateTime(2026, 12, 31, 12);
  DateTime ago(int hours) => now.subtract(Duration(hours: hours));

  bool due({
    BackupInterval interval = BackupInterval.daily,
    DateTime? success,
    DateTime? attempt,
    DateTime? changed,
  }) =>
      backupDue(
        interval: interval,
        now: now,
        lastSuccess: success,
        lastAttempt: attempt,
        libraryChanged: changed,
      );

  test('only when on, not empty, old enough and changed', () {
    expect(due(changed: ago(1)), isTrue);
    expect(due(interval: BackupInterval.off, changed: ago(1)), isFalse);
    expect(due(), isFalse);
    expect(due(success: ago(30), attempt: ago(30), changed: ago(1)), isTrue);
    expect(due(success: ago(2), attempt: ago(2), changed: ago(1)), isFalse);
    expect(due(success: ago(30), attempt: ago(30), changed: ago(40)), isFalse);
  });

  test('waits after a failure', () {
    expect(due(attempt: ago(1), changed: ago(2)), isFalse);
    expect(due(attempt: ago(7), changed: ago(8)), isTrue);
  });
}
