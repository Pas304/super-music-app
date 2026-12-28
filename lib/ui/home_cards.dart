import 'package:material_ui/material_ui.dart';

import '../core/app_controller.dart';
import '../core/radio.dart';
import 'import_dialog.dart';

/// A small cover beside a title; two of them share a row.
class QuickTile extends StatelessWidget {
  const QuickTile({
    super.key,
    required this.art,
    required this.title,
    required this.onTap,
  });

  /// Gets [height] both ways.
  final Widget art;
  final String title;
  final VoidCallback onTap;

  static double height(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(40).clamp(56, 120);

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height(context),
    child: Material(
      color: AppScope.of(context).theme.surface,
      borderRadius: BorderRadius.circular(
        AppScope.of(context).theme.radius.clamp(0, 12),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Row(
          children: [
            AspectRatio(aspectRatio: 1, child: art),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelLarge
                    ?.copyWith(fontWeight: FontWeight.bold, height: 1.2),
              ),
            ),
            const SizedBox(width: 8),
          ],
        ),
      ),
    ),
  );
}

/// What stands for the liked songs: they have no cover of their own.
class LikedCover extends StatelessWidget {
  const LikedCover({super.key});

  @override
  Widget build(BuildContext context) => const DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF4B1FD6), Color(0xFFB9A6FF)],
      ),
    ),
    child: FractionallySizedBox(
      widthFactor: 0.45,
      heightFactor: 0.45,
      child: FittedBox(child: Icon(Icons.favorite, color: Colors.white)),
    ),
  );
}

/// The photo of an artist, looked up when it is first shown.
class ArtistPhoto extends StatefulWidget {
  const ArtistPhoto(this.name, {super.key, required this.size});

  final String name;
  final double size;

  @override
  State<ArtistPhoto> createState() => _ArtistPhotoState();
}

class _ArtistPhotoState extends State<ArtistPhoto> {
  Future<String?>? _photo;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _photo ??= AppScope.of(context).findArtistPhoto(widget.name);
  }

  @override
  void didUpdateWidget(ArtistPhoto old) {
    super.didUpdateWidget(old);
    if (old.name != widget.name) {
      _photo = AppScope.of(context).findArtistPhoto(widget.name);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _photo,
    initialData: AppScope.of(context).artistPhoto(widget.name),
    builder: (context, snapshot) => snapshot.data == null
        ? ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Icon(Icons.person, size: widget.size / 2),
          )
        : PlaylistCover(snapshot.data, size: widget.size),
  );
}

/// An artist's round photo over the name.
class ArtistCircle extends StatelessWidget {
  const ArtistCircle(this.name, {super.key});

  final String name;

  static const size = 120.0;

  static double height(BuildContext context) =>
      size + 24 + MediaQuery.textScalerOf(context).scale(20);

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: () => AppScope.of(context).openArtist(name),
    borderRadius: BorderRadius.circular(AppScope.of(context).theme.radius),
    child: Padding(
      padding: const EdgeInsets.all(8),
      child: SizedBox(
        width: size,
        child: Column(
          children: [
            ClipOval(
              child: SizedBox.square(
                dimension: size,
                child: ArtistPhoto(name, key: ValueKey(name), size: size),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ],
        ),
      ),
    ),
  );
}

/// An artist's photo, with the name of the mix on a band of colour.
class ArtistMixCover extends StatelessWidget {
  const ArtistMixCover(this.mix, {super.key, required this.size});

  final Mix mix;
  final double size;

  @override
  Widget build(BuildContext context) {
    final color = HSLColor.fromAHSL(
      1,
      mix.number * 67 % 360,
      0.65,
      0.34,
    ).toColor();
    return ClipRRect(
      borderRadius: BorderRadius.circular(
        AppScope.of(context).theme.radius.clamp(0, 40),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          ArtistPhoto(
            mix.label.substring(0, mix.label.length - ' Mix'.length),
            size: size,
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0.35, 0.75],
                colors: [color.withValues(alpha: 0), color],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(10),
            child: Align(
              alignment: Alignment.bottomLeft,
              child: Text(
                mix.label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textScaler: TextScaler.noScaling,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  height: 1.1,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A wide card that says what is in a playlist, with its buttons.
class FeatureCard extends StatelessWidget {
  const FeatureCard({
    super.key,
    required this.art,
    required this.title,
    required this.subtitle,
    required this.songs,
    required this.onOpen,
    required this.onSave,
    required this.onPlay,
  });

  final Widget art;
  final String title;
  final String subtitle;

  /// Some of what is in it.
  final String songs;
  final VoidCallback onOpen;
  final VoidCallback onSave;
  final VoidCallback onPlay;

  static const _art = 112.0;

  static double height(BuildContext context) =>
      _art + 88 + MediaQuery.textScalerOf(context).scale(40);

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Container(
          width: (MediaQuery.sizeOf(context).width - 48).clamp(200, 360),
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  SizedBox.square(dimension: _art, child: art),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          subtitle,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: Text(
                  songs,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodySmall,
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  IconButton.outlined(
                    tooltip: 'Save $title to a playlist',
                    icon: const Icon(Icons.add),
                    onPressed: onSave,
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    tooltip: 'Play $title',
                    icon: const Icon(Icons.play_arrow),
                    onPressed: onPlay,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
