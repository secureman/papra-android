import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'backup_job.dart';
import 'file_channel.dart';
import 'local_library.dart';
import 'text_extractor.dart';

/// Shows whatever is running (backup, restore, copy, text recognition) at the
/// bottom of every screen.
class ProgressBanner extends ConsumerWidget {
  const ProgressBanner({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final job = ref.watch(backupJobProvider);
    return ListenableBuilder(
      listenable: Listenable.merge([copyProgress, indexingStatus, ocrPage]),
      builder: (context, _) {
        final rows = <Widget>[
          if (job.running) _row(job.label!, job.fraction),
          if (!job.running && copyProgress.value != null)
            _row('Copying file…', copyProgress.value! < 0 ? null : copyProgress.value),
          if (indexingStatus.value case final status?) _indexing(status),
        ];
        // The tree above [child] keeps the same shape so its state survives.
        return Column(
          children: [
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                removeBottom: rows.isNotEmpty,
                child: child,
              ),
            ),
            if (rows.isNotEmpty)
              Material(
                elevation: 8,
                child: SafeArea(
                  top: false,
                  child: Column(mainAxisSize: MainAxisSize.min, children: rows),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _indexing(IndexingStatus status) {
    final page = ocrPage.value;
    final pageText = page == null ? '' : ' · page ${page.$1}/${page.$2}';
    final pageFraction = page == null ? 0.0 : (page.$1 - 1) / page.$2;
    return _row(
      'Reading text ${status.done + 1}/${status.total}$pageText\n${status.name}',
      (status.done + pageFraction) / status.total,
    );
  }

  Widget _row(String text, double? fraction) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              fraction == null ? text : '$text  ${(fraction * 100).floor()}%',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
            LinearProgressIndicator(value: fraction),
          ],
        ),
      );
}
