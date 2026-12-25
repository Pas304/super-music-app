import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import 'track_list.dart';
import 'youtube_stub.dart' if (dart.library.js_interop) 'youtube_web.dart';

/// YouTube's own player, for songs that no other source has. Its terms want it
/// visible while it plays, and at least 200 pixels wide and high.
class VideoPanel extends StatelessWidget {
  const VideoPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final player = AppScope.of(context).player;
    return ValueListenableBuilder(
      valueListenable: player.video,
      builder: (context, track, _) => track == null
          ? const SizedBox.shrink()
          : Align(
              alignment: Alignment.bottomRight,
              heightFactor: 1,
              child: SizedBox(
                width: 480,
                child: Material(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ListTile(
                        dense: true,
                        title: Text(track.title, maxLines: 1),
                        subtitle: ArtistNames(track.artist),
                        trailing: IconButton(
                          tooltip: 'Close video',
                          icon: const Icon(Icons.close),
                          onPressed: () => player.video.value = null,
                        ),
                      ),
                      AspectRatio(
                        aspectRatio: 16 / 9,
                        child: HtmlElementView.fromTagName(
                          key: ValueKey(track.id),
                          tagName: 'div',
                          onElementCreated: (host) => showYouTube(
                            host,
                            track.uri,
                            (failed) => player.videoEnded(failed: failed),
                            (playing) => player.videoPlaying.value = playing,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}
