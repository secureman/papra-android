import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/storage/settings_store.dart';
import '../../core/theme/theme_controller.dart';

/// Settings tab: appearance and about.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          _sectionHeader(context, 'Appearance'),
          Card(
            margin: EdgeInsets.zero,
            child: RadioGroup<AppThemeMode>(
              groupValue: themeMode,
              onChanged: (mode) {
                if (mode != null) ref.read(themeModeProvider.notifier).setMode(mode);
              },
              child: const Column(
                children: [
                  RadioListTile<AppThemeMode>(
                    title: Text('System default'),
                    subtitle: Text('Follow the device setting'),
                    value: AppThemeMode.system,
                  ),
                  RadioListTile<AppThemeMode>(
                    title: Text('Light'),
                    value: AppThemeMode.light,
                  ),
                  RadioListTile<AppThemeMode>(
                    title: Text('Dark'),
                    value: AppThemeMode.dark,
                  ),
                ],
              ),
            ),
          ),
          _sectionHeader(context, 'About'),
          Card(
            margin: EdgeInsets.zero,
            child: Column(
              children: [
                ListTile(
                  dense: true,
                  leading: Icon(Icons.info_outline, color: scheme.onSurfaceVariant),
                  title: const Text('Papra'),
                  subtitle: const Text('Offline version 0.1.0 — everything stays on this device'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionHeader(BuildContext context, String title) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 8),
        child: Text(title, style: Theme.of(context).textTheme.titleSmall),
      );
}
