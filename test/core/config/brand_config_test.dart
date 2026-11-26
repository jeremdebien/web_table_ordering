import 'package:flutter_test/flutter_test.dart';
import 'package:web_table_ordering/core/config/brand_config.dart';

void main() {
  group('BrandConfig.fromKey', () {
    test('resolves every store key', () {
      expect(BrandConfig.fromKey('nyx').id, BrandId.nyx);
      expect(BrandConfig.fromKey('ramen-ibuki').id, BrandId.ramenIbuki);
      expect(BrandConfig.fromKey('ikoka').id, BrandId.ikoka);
      expect(BrandConfig.fromKey('a1-shabu').id, BrandId.a1Shabu);
    });

    test('A1 aliases', () {
      expect(BrandConfig.fromKey('A1_Shabu').id, BrandId.a1Shabu);
      expect(BrandConfig.fromKey('shabu').id, BrandId.a1Shabu);
      expect(BrandConfig.fromKey('a1').id, BrandId.a1Shabu);
    });

    test('company aliases still fall back to Nyx', () {
      expect(BrandConfig.fromKey('vikings-dev').id, BrandId.nyx);
      expect(BrandConfig.fromKey('').id, BrandId.nyx);
    });
  });

  test('A1 uses its own assets and wording', () {
    const a1 = BrandConfig.a1Shabu;
    expect(a1.welcomeTitle, 'Welcome to A1 Shabu Shabu');
    expect(a1.tagline, 'Premium hot pot, simmered your way.');
    expect(a1.backgroundAsset, 'assets/images/a1_shabu.jpg');
    expect(a1.logoAsset, 'assets/images/a1_shabu_logo.png');
    expect(a1.menuHeroAsset, 'assets/images/a1_shabu_menubg.jpg');
  });
}
