import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'kiosk_device_settings.dart';

/// Keeps this device's [KioskDeviceSettings] in SharedPreferences. The rest of
/// the app only talks to this class, so settings can move to a server table
/// later without touching the UI.
class KioskSettingsRepository {
  static const _key = 'kiosk_device_settings';

  final SharedPreferences _prefs;

  /// Current settings; listen to react when staff change them.
  final ValueNotifier<KioskDeviceSettings> settings;

  KioskSettingsRepository(this._prefs) : settings = ValueNotifier(_read(_prefs));

  KioskDeviceSettings get current => settings.value;

  static KioskDeviceSettings _read(SharedPreferences prefs) {
    final raw = prefs.getString(_key);
    if (raw == null) return KioskDeviceSettings.defaults;
    try {
      final json = jsonDecode(raw);
      if (json is Map<String, dynamic>) return KioskDeviceSettings.fromJson(json);
    } catch (e) {
      debugPrint('[kiosk] unreadable device settings, using defaults: $e');
    }
    return KioskDeviceSettings.defaults;
  }

  Future<void> save(KioskDeviceSettings value) async {
    await _prefs.setString(_key, jsonEncode(value.toJson()));
    settings.value = value;
  }

  Future<void> reset() async {
    await _prefs.remove(_key);
    settings.value = KioskDeviceSettings.defaults;
  }
}
