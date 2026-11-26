import 'package:flutter/material.dart';
import 'app_config.dart';

/// Supported store designs on this unified branch.
enum BrandId {
  nyx,
  ramenIbuki,
  ikoka,
  a1Shabu,
}

/// Single source of truth for per-store branding (assets, titles, taglines, and
/// PIN login aesthetics). Selected via `--dart-define=CLIENT_ID=<name>` (or
/// `BRAND=<name>` / `.env` `CLIENT_ID`), so all stores live on a single branch.
class BrandConfig {
  final BrandId id;
  final String key;
  final String displayName;
  final String welcomeTitle;
  final String tagline;
  final String backgroundAsset;
  final String logoAsset;
  final String menuHeroAsset;

  // Staff PIN login styling variations
  final bool pinShowLogoAndTitle;
  final bool pinUseCardContainer;
  final bool pinBorderedKeypad;
  final Color pinSignInButtonColor;
  final Color pinSignInTextColor;
  final Color pinDisabledButtonColor;

  const BrandConfig({
    required this.id,
    required this.key,
    required this.displayName,
    required this.welcomeTitle,
    required this.tagline,
    required this.backgroundAsset,
    required this.logoAsset,
    required this.menuHeroAsset,
    this.pinShowLogoAndTitle = true,
    this.pinUseCardContainer = false,
    this.pinBorderedKeypad = false,
    this.pinSignInButtonColor = const Color.fromARGB(255, 235, 209, 16),
    this.pinSignInTextColor = Colors.black,
    this.pinDisabledButtonColor = const Color(0xfff25125),
  });

  AssetImage get backgroundImage => AssetImage(backgroundAsset);
  AssetImage get menuHeroImage => AssetImage(menuHeroAsset);

  static const BrandConfig nyx = BrandConfig(
    id: BrandId.nyx,
    key: 'nyx',
    displayName: 'Nyx',
    welcomeTitle: 'Welcome to Nyx',
    tagline: 'A place where gastronomy meets grandeur.',
    backgroundAsset: 'assets/images/nyx.jpg',
    logoAsset: 'assets/images/nyx_logo.jpg',
    menuHeroAsset: 'assets/images/menubg_v3.jpeg',
  );

  static const BrandConfig ramenIbuki = BrandConfig(
    id: BrandId.ramenIbuki,
    key: 'ramen-ibuki',
    displayName: 'Ramen Ibuki',
    welcomeTitle: 'Welcome to Ramen Ibuki',
    tagline: 'The Essence of Japan. The Pinnacle of Dashi.',
    backgroundAsset: 'assets/images/ramen_ibuki.jpg',
    logoAsset: 'assets/images/ramen_ibuki_logo.jpg',
    menuHeroAsset: 'assets/images/ramen_ibuki_menubg.jpg',
  );

  static const BrandConfig ikoka = BrandConfig(
    id: BrandId.ikoka,
    key: 'ikoka',
    displayName: 'IKOKA',
    welcomeTitle: 'Welcome to IKOKA',
    tagline: 'A place where gastronomy meets grandeur.',
    backgroundAsset: 'assets/images/welcome_ikoka.png',
    logoAsset: 'assets/images/ikoka_logo.png',
    menuHeroAsset: 'assets/images/ikoka_header.png',
    pinShowLogoAndTitle: false,
    pinUseCardContainer: true,
    pinBorderedKeypad: true,
    pinSignInButtonColor: Color.fromARGB(255, 216, 5, 5),
    pinSignInTextColor: Colors.white,
    pinDisabledButtonColor: Colors.white,
  );

  /// A1 Premium Shabu-Shabu (Vikings group hot pot). Light, natural look to
  /// match its green leaf logo and bright marble/wood interiors.
  static const BrandConfig a1Shabu = BrandConfig(
    id: BrandId.a1Shabu,
    key: 'a1-shabu',
    displayName: 'A1 Shabu Shabu',
    welcomeTitle: 'Welcome to A1 Shabu Shabu',
    tagline: 'Premium hot pot, simmered your way.',
    backgroundAsset: 'assets/images/a1_shabu.jpg',
    logoAsset: 'assets/images/a1_shabu_logo.png',
    menuHeroAsset: 'assets/images/a1_shabu_menubg.jpg',
    pinSignInButtonColor: Color(0xFF5B8C3A),
    pinSignInTextColor: Colors.white,
    pinDisabledButtonColor: Color(0xFF5B8C3A),
  );

  /// Resolves a brand from a client/brand identifier (`nyx`, `ramen-ibuki`, `ikoka`, `a1-shabu`).
  /// Company/branch aliases like `vikings` or `vikings-dev` map to [nyx].
  static BrandConfig fromKey(String rawKey) {
    final normalized = rawKey.trim().toLowerCase().replaceAll('_', '-');
    if (normalized.contains('ramen') || normalized.contains('ibuki')) {
      return ramenIbuki;
    }
    if (normalized.contains('ikoka')) {
      return ikoka;
    }
    if (normalized.contains('shabu') || normalized == 'a1') {
      return a1Shabu;
    }
    return nyx;
  }

  /// Active brand for the running app.
  static BrandConfig get current => fromKey(AppConfig.clientId);
}
