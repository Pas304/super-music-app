import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/models.dart';
import 'track_list.dart';

void openQueue(BuildContext context) => unawaited(
  showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close queue',
    pageBuilder: (_, _, _) => const Align(
      alignment: Alignment.centerRight,
      child: Drawer(
        width: 400,
        // Its own messenger: the page's messages would be behind it.
        child: ScaffoldMessenger(
          child: Scaffold(body: SafeArea(child: QueueView())),
        ),
      ),
    ),
  ),
);

class QueueButton extends StatelessWidget {
  const QueueButton({super.key});

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Queue',
    icon: const Icon(Icons.queue_music),
    onPressed: () => openQueue(context),
  );
}

/// What plays now and what comes next, which can be dragged into another order.
class QueueView extends StatelessWidget {
  const QueueView({super.key});

  @override
  Widget build(BuildContext context) {
    final handler = AppScope.of(context).player;
    final player = handler.player;
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Text(text, style: Theme.of(context).textTheme.titleMedium),
    );
    return StreamBuilder(
      stream: player.sequenceStateStream,
      builder: (context, _) {
        final queue = player.sequence;
        final current = handler.track;
        final first = (player.currentIndex ?? -1) + 1;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: heading('Queue')),
                IconButton(
                  tooltip: 'Close queue',
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
            if (current != null) ...[
              heading('Now playing'),
              TrackTile(
                track: current,
                selected: true,
                onTap: () {},
                trailing: TrackMenu(current),
              ),
            ],
            heading('Up next'),
            Expanded(
              child: first >= queue.length
                  ? const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 16),
                      child: Text(
                        'Nothing yet. Use ⋮ on a song to add it here.',
                      ),
                    )
                  : ReorderableListView.builder(
                      buildDefaultDragHandles: false,
                      itemCount: queue.length - first,
                      onReorderItem: (from, to) => unawaited(
                        player.moveAudioSource(first + from, first + to),
                      ),
                      itemBuilder: (context, i) {
                        final source = queue[first + i];
                        final track = source.tag as Track;
                        return TrackTile(
                          key: ObjectKey(source),
                          track: track,
                          onTap: () async {
                            await player.seek(Duration.zero, index: first + i);
                            await handler.play();
                          },
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Remove from queue',
                                icon: const Icon(Icons.close, size: 20),
                                onPressed: () =>
                                    player.removeAudioSourceAt(first + i),
                              ),
                              TrackMenu(track),
                              ReorderableDragStartListener(
                                index: i,
                                child: const Tooltip(
                                  message: 'Drag to reorder',
                                  child: Icon(Icons.drag_handle),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}
