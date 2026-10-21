import 'package:flutter/material.dart';

import '../config/app_config.dart';

/// Rendition widths requested from Storage. Roughly 2x the largest on-screen
/// size so images stay sharp on high-DPI phones.
enum ItemImageSize {
  /// Cart / order rows, admin thumbnails.
  thumb(160),

  /// Menu grid cards.
  card(400),

  /// Add-item sheet hero.
  hero(1000),

  /// Full-resolution original (full-screen viewer).
  original(0);

  const ItemImageSize(this.width);
  final int width;
}

/// Item image loaded at the rendition [size] instead of the full original
/// (originals were up to ~2MB PNGs).
///
/// Deliberately NOT `WebHtmlElementStrategy.prefer`: each `<img>` becomes a
/// platform view layered over CanvasKit, and scrolling a grid of them (e.g.
/// swiping the category bar) crashed iOS Safari with "A problem repeatedly
/// occurred". [cacheWidth] also caps the decoded bitmap size.
class ItemNetworkImage extends StatelessWidget {
  final String url;
  final ItemImageSize size;
  final BoxFit fit;
  final Widget placeholder;

  const ItemNetworkImage({
    super.key,
    required this.url,
    required this.size,
    required this.placeholder,
    this.fit = BoxFit.cover,
  });

  static String resolve(String url, ItemImageSize size) =>
      size == ItemImageSize.original ? url : AppConfig.sizedImageUrl(url, size.width);

  @override
  Widget build(BuildContext context) {
    return Image.network(
      resolve(url, size),
      fit: fit,
      cacheWidth: size == ItemImageSize.original ? null : size.width,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded) return child;
        return Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(child: ColoredBox(color: Colors.grey.shade100)),
            AnimatedOpacity(
              opacity: frame == null ? 0 : 1,
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              child: child,
            ),
          ],
        );
      },
      errorBuilder: (_, _, _) => placeholder,
    );
  }
}
