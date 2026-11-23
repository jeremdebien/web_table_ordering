import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../config/brand_config.dart';
import '../errors/app_error.dart';
import '../utils/splash_dismisser.dart';
import '../widgets/error_panel.dart';

/// Unknown route or a QR that resolved to nothing. Branded layout (store
/// background + logo) instead of the old 404 picture.
class NotFoundPage extends StatelessWidget {
  const NotFoundPage({super.key});

  @override
  Widget build(BuildContext context) {
    // Wrapped so a failed QR resolve (or any cold-load 404) lifts the HTML
    // loading splash instead of leaving it stuck over the page.
    return SplashDismisser(
      precache: BrandConfig.current.backgroundImage,
      child: Scaffold(
        body: ErrorPanel(
          layout: ErrorPanelLayout.fullScreen,
          showLogo: true,
          icon: Icons.explore_off_rounded,
          title: 'Page not found',
          error: const AppError.pageNotFound(),
          // `/` is the welcome page on the guest app and staff home on the waiter app.
          actionLabel: 'Back to home',
          actionIcon: Icons.home_rounded,
          onAction: () => context.go('/'),
        ),
      ),
    );
  }
}
