import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_table_ordering/features/kiosk/data/kiosk_device_settings.dart';
import 'package:web_table_ordering/features/kiosk/data/kiosk_settings_repository.dart';

void main() {
  group('KioskDeviceSettings', () {
    test('JSON round-trip keeps every field', () {
      const s = KioskDeviceSettings(
        deviceName: 'Counter',
        menuGroupId: 7,
        customItemBarcodes: ['A1', 'B2'],
        fixedTableName: 'C6',
        customerName: CustomerNameMode.off,
        idleResetSeconds: 30,
        categoryBar: CategoryBarMode.never,
        gridColumns: 3,
        hidePrices: true,
        hideDescriptions: true,
      );
      expect(KioskDeviceSettings.fromJson(s.toJson()), s);
    });

    test('missing or malformed fields fall back to defaults', () {
      final s = KioskDeviceSettings.fromJson({
        'customerName': 'bogus',
        'idleResetSeconds': -5,
        'gridColumns': 0,
        'deviceName': '   ',
        'hidePrices': 'yes',
      });
      expect(s, KioskDeviceSettings.defaults);
      expect(KioskDeviceSettings.fromJson({}), KioskDeviceSettings.defaults);
    });

    test('category bar auto hides for a single category', () {
      const auto = KioskDeviceSettings();
      expect(auto.showsCategoryBar(1), isFalse);
      expect(auto.showsCategoryBar(2), isTrue);
      expect(const KioskDeviceSettings(categoryBar: CategoryBarMode.always).showsCategoryBar(1), isTrue);
      expect(const KioskDeviceSettings(categoryBar: CategoryBarMode.never).showsCategoryBar(5), isFalse);
    });

    test('copyWith can clear nullable fields', () {
      const s = KioskDeviceSettings(menuGroupId: 3, fixedTableName: 'A1');
      final cleared = s.copyWith(menuGroupId: () => null, fixedTableName: () => null);
      expect(cleared.menuGroupId, isNull);
      expect(cleared.fixedTableName, isNull);
    });
  });

  test('custom items: null means none, empty list is still custom', () {
    expect(KioskDeviceSettings.defaults.usesCustomItems, isFalse);
    final s = KioskDeviceSettings.fromJson({'customItemBarcodes': ['X', 3, 'Y']});
    expect(s.customItemBarcodes, ['X', 'Y']);
    expect(const KioskDeviceSettings(customItemBarcodes: []).usesCustomItems, isTrue);
  });

  group('KioskSettingsRepository', () {
    test('persists, notifies and resets', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final repo = KioskSettingsRepository(prefs);
      expect(repo.current, KioskDeviceSettings.defaults);

      var notified = 0;
      repo.settings.addListener(() => notified++);
      await repo.save(const KioskDeviceSettings(menuGroupId: 2));
      expect(notified, 1);
      expect(KioskSettingsRepository(prefs).current.menuGroupId, 2);

      await repo.reset();
      expect(KioskSettingsRepository(prefs).current, KioskDeviceSettings.defaults);
    });

    test('corrupt stored value loads defaults', () async {
      SharedPreferences.setMockInitialValues({'kiosk_device_settings': 'not json'});
      final prefs = await SharedPreferences.getInstance();
      expect(KioskSettingsRepository(prefs).current, KioskDeviceSettings.defaults);
    });
  });
}
