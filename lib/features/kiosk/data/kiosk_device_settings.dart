/// How the kiosk checkout treats the customer's name.
enum CustomerNameMode { required, optional, off }

/// Whether the menu's category pill bar is shown. [auto] hides it when the
/// menu has only one category.
enum CategoryBarMode { auto, always, never }

/// Per-device kiosk configuration, set by staff in the hidden Device settings
/// page and kept on the device (see KioskSettingsRepository).
class KioskDeviceSettings {
  /// Staff-facing label for this device (settings page / diagnostics).
  final String? deviceName;

  /// Menu group (migration 0052) this device shows instead of the store menu.
  /// Null means the store menu (active group, or the web-curation flag).
  final int? menuGroupId;

  /// Items picked on this device (barcodes), kept only on the kiosk. When set
  /// it wins over [menuGroupId]; null means no custom selection.
  final List<String>? customItemBarcodes;

  /// Whether this device shows its own item selection.
  bool get usesCustomItems => customItemBarcodes != null;

  /// Table every order goes to; when set, checkout skips the table field.
  final String? fixedTableName;

  final CustomerNameMode customerName;

  /// Seconds without a touch, with items in the cart, before the "Are you
  /// still there?" prompt. 0 turns idle reset off.
  final int idleResetSeconds;

  final CategoryBarMode categoryBar;

  /// Fixed number of menu grid columns; null keeps the responsive layout.
  final int? gridColumns;

  final bool hidePrices;
  final bool hideDescriptions;

  const KioskDeviceSettings({
    this.deviceName,
    this.menuGroupId,
    this.customItemBarcodes,
    this.fixedTableName,
    this.customerName = CustomerNameMode.required,
    this.idleResetSeconds = 90,
    this.categoryBar = CategoryBarMode.auto,
    this.gridColumns,
    this.hidePrices = false,
    this.hideDescriptions = false,
  });

  static const defaults = KioskDeviceSettings();

  /// Whether the category bar shows for a menu with [categoryCount] categories.
  bool showsCategoryBar(int categoryCount) => switch (categoryBar) {
        CategoryBarMode.always => true,
        CategoryBarMode.never => false,
        CategoryBarMode.auto => categoryCount > 1,
      };

  KioskDeviceSettings copyWith({
    String? Function()? deviceName,
    int? Function()? menuGroupId,
    List<String>? Function()? customItemBarcodes,
    String? Function()? fixedTableName,
    CustomerNameMode? customerName,
    int? idleResetSeconds,
    CategoryBarMode? categoryBar,
    int? Function()? gridColumns,
    bool? hidePrices,
    bool? hideDescriptions,
  }) =>
      KioskDeviceSettings(
        deviceName: deviceName != null ? deviceName() : this.deviceName,
        menuGroupId: menuGroupId != null ? menuGroupId() : this.menuGroupId,
        customItemBarcodes:
            customItemBarcodes != null ? customItemBarcodes() : this.customItemBarcodes,
        fixedTableName: fixedTableName != null ? fixedTableName() : this.fixedTableName,
        customerName: customerName ?? this.customerName,
        idleResetSeconds: idleResetSeconds ?? this.idleResetSeconds,
        categoryBar: categoryBar ?? this.categoryBar,
        gridColumns: gridColumns != null ? gridColumns() : this.gridColumns,
        hidePrices: hidePrices ?? this.hidePrices,
        hideDescriptions: hideDescriptions ?? this.hideDescriptions,
      );

  Map<String, dynamic> toJson() => {
        'deviceName': deviceName,
        'menuGroupId': menuGroupId,
        'customItemBarcodes': customItemBarcodes,
        'fixedTableName': fixedTableName,
        'customerName': customerName.name,
        'idleResetSeconds': idleResetSeconds,
        'categoryBar': categoryBar.name,
        'gridColumns': gridColumns,
        'hidePrices': hidePrices,
        'hideDescriptions': hideDescriptions,
      };

  /// Missing or malformed fields fall back to their defaults, so settings
  /// saved by an older build still load.
  factory KioskDeviceSettings.fromJson(Map<String, dynamic> json) {
    T? as<T>(String key) => json[key] is T ? json[key] as T : null;
    String? text(String key) {
      final v = as<String>(key)?.trim();
      return (v == null || v.isEmpty) ? null : v;
    }

    E enumOf<E extends Enum>(List<E> values, String key, E fallback) =>
        values.where((e) => e.name == json[key]).firstOrNull ?? fallback;

    const d = defaults;
    final idle = as<num>('idleResetSeconds')?.toInt();
    final cols = as<num>('gridColumns')?.toInt();
    return KioskDeviceSettings(
      deviceName: text('deviceName'),
      menuGroupId: as<num>('menuGroupId')?.toInt(),
      customItemBarcodes: as<List>('customItemBarcodes')?.whereType<String>().toList(),
      fixedTableName: text('fixedTableName'),
      customerName: enumOf(CustomerNameMode.values, 'customerName', d.customerName),
      idleResetSeconds: (idle == null || idle < 0) ? d.idleResetSeconds : idle,
      categoryBar: enumOf(CategoryBarMode.values, 'categoryBar', d.categoryBar),
      gridColumns: (cols == null || cols < 1) ? null : cols,
      hidePrices: as<bool>('hidePrices') ?? d.hidePrices,
      hideDescriptions: as<bool>('hideDescriptions') ?? d.hideDescriptions,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is KioskDeviceSettings && _key(other) == _key(this);

  @override
  int get hashCode => _key(this).hashCode;

  static String _key(KioskDeviceSettings s) => s.toJson().toString();
}
