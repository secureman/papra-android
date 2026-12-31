import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/auth/auth_controller.dart';
import 'backup_job.dart';
import 'local_api_client.dart';

/// Checks for a due backup when the app is opened or returned to. Android
/// only lets the service start while the app is in front.
class AutoBackup extends ConsumerStatefulWidget {
  const AutoBackup({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<AutoBackup> createState() => _AutoBackupState();
}

class _AutoBackupState extends ConsumerState<AutoBackup> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _check);
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  void _check() {
    if (!mounted) return;
    final client = ref.read(apiClientProvider);
    if (client is LocalApiClient) {
      ref.read(backupJobProvider.notifier).backupIfDue(client);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
