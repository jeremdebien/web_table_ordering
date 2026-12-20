import 'dart:convert';

import 'package:get_it/get_it.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/config/app_variant.dart';
import '../../auth/data/auth_session_store.dart';

/// Who is sending an order round, for the kitchen slip's Placed By line
/// (consolidator migration 0101: sales_order_item.placed_source / placed_label /
/// placed_by). Never used for merging or displaying lines.
class OrderSource {
  /// 'kiosk' | 'waiter' | 'qr'
  final String source;

  /// Kiosk device name (kiosk only).
  final String? label;

  /// Logged-in staff user id (waiter only); the server looks up the name.
  final int? userId;

  const OrderSource(this.source, {this.label, this.userId});

  /// The sales_order_item columns for this sender.
  Map<String, dynamic> toColumns() => {
        'placed_source': source,
        'placed_label': label,
        'placed_by': userId,
      };

  /// Kiosk build → the kiosk's name; a staff login → that user; else a guest
  /// QR order. A staff member logged in on a kiosk is still the kiosk.
  static OrderSource resolve({required AppVariant variant, String? kioskName, int? staffUserId}) {
    if (variant == AppVariant.kiosk) {
      final name = kioskName?.trim() ?? '';
      return OrderSource('kiosk', label: name.isNotEmpty ? name : 'Kiosk');
    }
    if (staffUserId != null) return OrderSource('waiter', userId: staffUserId);
    return const OrderSource('qr');
  }
}

/// Reads the current sender from this device: the build variant, the kiosk
/// settings (KioskSettingsRepository's 'kiosk_device_settings') and the waiter
/// session (AuthSessionStore).
class OrderSourceProvider {
  final OrderSource Function() _read;

  OrderSourceProvider(this._read);

  /// Production wiring through the service locator; falls back to a guest QR
  /// order if storage is not available.
  factory OrderSourceProvider.fromDevice() => OrderSourceProvider(() {
        SharedPreferences? prefs;
        try {
          prefs = GetIt.instance<SharedPreferences>();
        } catch (_) {}
        return OrderSource.resolve(
          variant: AppVariant.current,
          kioskName: prefs == null ? null : kioskDeviceName(prefs),
          staffUserId: prefs == null ? null : AuthSessionStore(prefs).read()?.id,
        );
      });

  OrderSource current() => _read();

  /// The kiosk's staff-set device name, or null.
  static String? kioskDeviceName(SharedPreferences prefs) {
    final raw = prefs.getString('kiosk_device_settings');
    if (raw == null || raw.isEmpty) return null;
    try {
      final name = (jsonDecode(raw) as Map)['deviceName']?.toString().trim();
      return name == null || name.isEmpty ? null : name;
    } catch (_) {
      return null;
    }
  }
}
