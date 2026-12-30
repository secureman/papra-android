import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'shared/widgets/papra_logo_mark.dart';

class HomeShell extends StatelessWidget {
  const HomeShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  void _goBranch(int index) {
    navigationShell.goBranch(index, initialLocation: index == navigationShell.currentIndex);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('My documents')),
      drawer: Drawer(
        child: SafeArea(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                child: Row(
                  children: [
                    // Brand mark: rounded square soaked in the primary color
                    // (lime in dark mode, coral in light) with the white
                    // Papra document glyph.
                    const PapraLogoMark(size: 40),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Papra',
                            style: Theme.of(context)
                                .textTheme
                                .titleLarge
                                ?.copyWith(
                                  color: Theme.of(context).colorScheme.primary,
                                  fontWeight: FontWeight.w700,
                                ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.delete_outline),
                title: const Text('Trash'),
                onTap: () {
                  Navigator.of(context).pop();
                  context.push('/trash');
                },
              ),
              ListTile(
                leading: const Icon(Icons.rule),
                title: const Text('Tagging rules'),
                onTap: () {
                  Navigator.of(context).pop();
                  context.push('/tagging-rules');
                },
              ),
              ListTile(
                leading: const Icon(Icons.save_alt),
                title: const Text('Backup & restore'),
                onTap: () {
                  Navigator.of(context).pop();
                  context.push('/library-backup');
                },
              ),
              ListTile(
                leading: const Icon(Icons.cloud_off_outlined),
                title: const Text('Open a .papra-backup'),
                onTap: () {
                  Navigator.of(context).pop();
                  context.push('/offline');
                },
              ),
            ],
          ),
        ),
      ),
      body: navigationShell,
      bottomNavigationBar: NavigationBar(
        selectedIndex: navigationShell.currentIndex,
        onDestinationSelected: _goBranch,
        destinations: const [
          NavigationDestination(icon: Icon(Icons.description_outlined), selectedIcon: Icon(Icons.description), label: 'Documents'),
          NavigationDestination(icon: Icon(Icons.folder_outlined), selectedIcon: Icon(Icons.folder), label: 'Folders'),
          NavigationDestination(icon: Icon(Icons.sell_outlined), selectedIcon: Icon(Icons.sell), label: 'Tags'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Settings'),
        ],
      ),
    );
  }
}
