import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/config/app_config.dart';
import '../../../../core/di/injection_container.dart';
import '../../../../core/errors/app_error.dart';
import '../../../menu/data/datasources/menu_data_source.dart';
import '../../../menu/data/models/menu_group_model.dart';
import '../../../menu/presentation/bloc/menu_bloc.dart';
import '../../../table/data/datasources/table_data_source.dart';
import '../../data/kiosk_device_settings.dart';
import '../../data/kiosk_settings_repository.dart';
import 'kiosk_item_picker_page.dart';

const _bg = Color(0xFF121212);
const _card = Color(0xFF1E1E1E);
const _gold = Color(0xFFC5A880);

/// Hidden per-device kiosk settings. Opened from KioskMenuPage by 5 taps in
/// the top-right corner and a PIN from a user with `web_menu_curation`.
/// Closes itself after a minute without a touch.
class KioskSettingsPage extends StatefulWidget {
  const KioskSettingsPage({super.key});

  @override
  State<KioskSettingsPage> createState() => _KioskSettingsPageState();
}

class _KioskSettingsPageState extends State<KioskSettingsPage> {
  static const _idleClose = Duration(seconds: 60);

  final _repo = sl<KioskSettingsRepository>();
  late KioskDeviceSettings _draft = _repo.current;
  late final _nameController = TextEditingController(text: _draft.deviceName ?? '');
  late final _tableController = TextEditingController(text: _draft.fixedTableName ?? '');

  List<MenuGroupModel>? _groups;
  String? _groupsError;
  bool _saving = false;
  String? _tableError;
  Timer? _idleTimer;

  // Diagnostics
  bool? _serverReachable;

  @override
  void initState() {
    super.initState();
    _bumpIdle();
    _loadGroups();
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    _nameController.dispose();
    _tableController.dispose();
    super.dispose();
  }

  void _bumpIdle() {
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleClose, () {
      if (mounted) Navigator.of(context).pop();
    });
  }

  Future<void> _loadGroups() async {
    try {
      final groups = await sl<MenuDataSource>().getMenuGroups();
      if (!mounted) return;
      setState(() {
        _groups = groups;
        _groupsError = null;
        _serverReachable = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _groups = const [];
        _groupsError = AppConfig.isLocal
            ? "Couldn't load menu groups: ${AppError.from(e).staffCause}"
            : 'Menu groups are only available in local mode.';
        _serverReachable = AppConfig.isLocal ? false : null;
      });
    }
  }

  /// The saved group was deleted in /staff/menu: the kiosk shows the store menu.
  bool get _groupMissing =>
      !_draft.usesCustomItems &&
      _draft.menuGroupId != null &&
      _groups != null &&
      _groupsError == null &&
      !_groups!.any((g) => g.id == _draft.menuGroupId);

  /// Dropdown value for "Custom items" (menu group ids are positive).
  static const _customValue = -1;

  Future<void> _pickItems() async {
    _idleTimer?.cancel();
    final picked = await Navigator.of(context).push<Set<String>>(
      MaterialPageRoute(
        builder: (_) => Theme(
          data: Theme.of(context),
          child: KioskItemPickerPage(initial: {...?_draft.customItemBarcodes}),
        ),
      ),
    );
    if (!mounted) return;
    _bumpIdle();
    if (picked != null) {
      _set(_draft.copyWith(customItemBarcodes: () => picked.toList()..sort()));
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    if (_draft.usesCustomItems && _draft.customItemBarcodes!.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Pick at least one item, or choose another menu.')),
      );
      return;
    }
    final table = _tableController.text.trim();
    setState(() {
      _saving = true;
      _tableError = null;
    });

    String? tableName;
    if (table.isNotEmpty) {
      try {
        // Store the POS's own spelling of the table name.
        tableName = (await sl<TableDataSource>().getTableByName(table)).description;
      } catch (e) {
        if (!mounted) return;
        final err = AppError.from(e);
        setState(() {
          _saving = false;
          _tableError = err.kind == AppErrorKind.notFound
              ? 'No table "$table" in the POS.'
              : "Couldn't check the table: ${err.staffCause}";
        });
        return;
      }
    }

    final name = _nameController.text.trim();
    await _repo.save(_draft.copyWith(
      deviceName: () => name.isEmpty ? null : name,
      fixedTableName: () => tableName,
    ));
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _reset() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reset device settings?'),
        content: const Text('This kiosk goes back to the store menu and default checkout.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Reset')),
        ],
      ),
    );
    if (ok != true) return;
    await _repo.reset();
    if (mounted) Navigator.of(context).pop();
  }

  void _set(KioskDeviceSettings value) => setState(() => _draft = value);

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _bumpIdle(),
      child: Theme(
        data: ThemeData.dark(useMaterial3: true).copyWith(
          scaffoldBackgroundColor: _bg,
          colorScheme: const ColorScheme.dark(primary: _gold, secondary: _gold),
        ),
        child: Scaffold(
          appBar: AppBar(
            backgroundColor: _bg,
            title: const Text('Device settings'),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 12),
                child: FilledButton(
                  onPressed: _saving ? null : _save,
                  child: _saving
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('Save'),
                ),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _section('Device', [
                TextField(
                  controller: _nameController,
                  decoration: const InputDecoration(labelText: 'Device name', hintText: 'e.g. Counter kiosk'),
                ),
              ]),
              _section('Menu', [
                _menuPicker(),
                if (_groupMissing)
                  const _Note('The selected menu group was deleted. This kiosk shows the store menu until you pick another.'),
                if (_groupsError != null) _Note(_groupsError!),
                const _Hint('Custom items are saved on this device only. Menu groups are edited in Staff → Menu. Sold-out and scheduled items still follow the POS.'),
              ]),
              _section('Checkout', [
                TextField(
                  controller: _tableController,
                  textCapitalization: TextCapitalization.characters,
                  decoration: InputDecoration(
                    labelText: 'Fixed table',
                    hintText: 'Leave empty to ask the customer',
                    errorText: _tableError,
                  ),
                ),
                const SizedBox(height: 12),
                _dropdown<CustomerNameMode>(
                  label: 'Customer name',
                  value: _draft.customerName,
                  items: const {
                    CustomerNameMode.required: 'Required',
                    CustomerNameMode.optional: 'Optional',
                    CustomerNameMode.off: "Don't ask",
                  },
                  onChanged: (v) => _set(_draft.copyWith(customerName: v)),
                ),
              ]),
              _section('Idle reset', [
                _dropdown<int>(
                  label: 'Clear the cart after no touch for',
                  value: _draft.idleResetSeconds,
                  items: {
                    0: 'Off',
                    30: '30 seconds',
                    60: '1 minute',
                    90: '90 seconds',
                    180: '3 minutes',
                    300: '5 minutes',
                    if (![0, 30, 60, 90, 180, 300].contains(_draft.idleResetSeconds))
                      _draft.idleResetSeconds: '${_draft.idleResetSeconds} seconds',
                  },
                  onChanged: (v) => _set(_draft.copyWith(idleResetSeconds: v)),
                ),
              ]),
              _section('Display', [
                _dropdown<CategoryBarMode>(
                  label: 'Category bar',
                  value: _draft.categoryBar,
                  items: const {
                    CategoryBarMode.auto: 'Auto (hide with one category)',
                    CategoryBarMode.always: 'Always show',
                    CategoryBarMode.never: 'Hide',
                  },
                  onChanged: (v) => _set(_draft.copyWith(categoryBar: v)),
                ),
                const SizedBox(height: 12),
                _dropdown<int>(
                  label: 'Menu columns',
                  value: _draft.gridColumns ?? 0,
                  items: const {0: 'Auto', 2: '2', 3: '3', 4: '4', 5: '5'},
                  onChanged: (v) => _set(_draft.copyWith(gridColumns: () => v == 0 ? null : v)),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Hide prices on menu cards'),
                  value: _draft.hidePrices,
                  onChanged: (v) => _set(_draft.copyWith(hidePrices: v)),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Hide item details on menu cards'),
                  value: _draft.hideDescriptions,
                  onChanged: (v) => _set(_draft.copyWith(hideDescriptions: v)),
                ),
              ]),
              _section('Diagnostics', [
                _row('Mode', AppConfig.isLocal ? 'Local (POS server)' : 'Online'),
                _row('Server', switch (_serverReachable) {
                  true => 'Reachable',
                  false => 'Not reachable',
                  null => AppConfig.isLocal ? 'Checking…' : '—',
                }),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      icon: const Icon(Icons.refresh),
                      label: const Text('Reload menu'),
                      onPressed: () {
                        sl<MenuBloc>().add(LoadMenu());
                        _loadGroups();
                        ScaffoldMessenger.of(context)
                            .showSnackBar(const SnackBar(content: Text('Reloading menu…')));
                      },
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.restart_alt),
                      label: const Text('Reset device settings'),
                      style: OutlinedButton.styleFrom(foregroundColor: Colors.redAccent),
                      onPressed: _reset,
                    ),
                  ],
                ),
              ]),
            ],
          ),
        ),
      ),
    );
  }

  Widget _menuPicker() {
    final groups = _groups;
    if (groups == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: LinearProgressIndicator(),
      );
    }
    final int? selected = _draft.usesCustomItems
        ? _customValue
        : (groups.any((g) => g.id == _draft.menuGroupId) ? _draft.menuGroupId : null);
    final count = _draft.customItemBarcodes?.length ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<int?>(
          initialValue: selected,
          decoration: const InputDecoration(labelText: 'Menu shown on this kiosk'),
          items: [
            const DropdownMenuItem(value: null, child: Text('Store menu')),
            const DropdownMenuItem(value: _customValue, child: Text('Custom items (this device only)')),
            for (final g in groups)
              DropdownMenuItem(value: g.id, child: Text(g.isActive ? 'Group: ${g.name} (store active)' : 'Group: ${g.name}')),
          ],
          onChanged: (v) {
            if (v == _customValue) {
              _set(_draft.copyWith(menuGroupId: () => null, customItemBarcodes: () => _draft.customItemBarcodes ?? []));
              if (count == 0) _pickItems();
            } else {
              _set(_draft.copyWith(menuGroupId: () => v, customItemBarcodes: () => null));
            }
          },
        ),
        if (_draft.usesCustomItems) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const ValueKey('kiosk_choose_items'),
            icon: const Icon(Icons.checklist),
            label: Text(count == 0 ? 'Choose items' : 'Edit items ($count selected)'),
            onPressed: _pickItems,
          ),
        ],
      ],
    );
  }

  Widget _dropdown<T>({
    required String label,
    required T value,
    required Map<T, String> items,
    required ValueChanged<T> onChanged,
  }) =>
      DropdownButtonFormField<T>(
        initialValue: value,
        decoration: InputDecoration(labelText: label),
        items: [
          for (final e in items.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
        ],
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      );

  Widget _section(String title, List<Widget> children) => Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: _card, borderRadius: BorderRadius.circular(16)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: const TextStyle(color: _gold, fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      );

  Widget _row(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            SizedBox(width: 90, child: Text(label, style: TextStyle(color: Colors.white.withValues(alpha: 0.6)))),
            Expanded(child: Text(value)),
          ],
        ),
      );
}

class _Note extends StatelessWidget {
  final String text;
  const _Note(this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(text, style: const TextStyle(color: Colors.orangeAccent, fontSize: 13)),
      );
}

class _Hint extends StatelessWidget {
  final String text;
  const _Hint(this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(text, style: TextStyle(color: Colors.white.withValues(alpha: 0.5), fontSize: 12)),
      );
}
