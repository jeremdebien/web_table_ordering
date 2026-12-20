import 'package:flutter/material.dart';

import '../../../../core/di/injection_container.dart';
import '../../../../core/errors/app_error.dart';
import '../../../../core/widgets/error_panel.dart';
import '../../../../core/widgets/item_network_image.dart';
import '../../../menu/data/datasources/menu_data_source.dart';
import '../../../menu/data/models/category_model.dart';
import '../../../menu/data/models/department_model.dart';
import '../../../menu/data/models/item_model.dart';
import '../../../menu/domain/menu_ordering.dart';

const _bg = Color(0xff121212);
const _accent = Color(0xfff25125);

/// Picks the items this kiosk shows. Same layout as the staff Menu Visibility
/// screen (Department → collapsible Category with select-all → items), without
/// menu groups: the selection is returned (barcodes) and kept on the device
/// only. Pops the selection on Done, or null on back/cancel.
class KioskItemPickerPage extends StatefulWidget {
  final Set<String> initial;

  const KioskItemPickerPage({super.key, required this.initial});

  @override
  State<KioskItemPickerPage> createState() => _KioskItemPickerPageState();
}

class _KioskItemPickerPageState extends State<KioskItemPickerPage> {
  late final Set<String> _selected = {...widget.initial};
  final _searchController = TextEditingController();
  String _query = '';

  List<ItemModel>? _items;
  List<CategoryModel> _categories = const [];
  List<DepartmentModel> _departments = const [];
  Object? _error;

  /// Collapsed section keys (`dept_<id>` / `cat_<id>`). Empty = all expanded.
  final Set<String> _collapsed = {};

  bool get _dirty =>
      _selected.length != widget.initial.length || !_selected.containsAll(widget.initial);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      _items = null;
    });
    try {
      final ds = sl<MenuDataSource>();
      final r = await Future.wait([
        ds.getAllItemsForCuration(),
        ds.getCategories(),
        ds.getDepartments(),
      ]);
      if (!mounted) return;
      setState(() {
        _items = r[0] as List<ItemModel>;
        _categories = r[1] as List<CategoryModel>;
        _departments = r[2] as List<DepartmentModel>;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _toggleCollapsed(String key) => setState(() {
        if (!_collapsed.remove(key)) _collapsed.add(key);
      });

  void _setItems(Iterable<ItemModel> items, bool select) => setState(() {
        for (final i in items) {
          select ? _selected.add(i.barcode) : _selected.remove(i.barcode);
        }
      });

  Future<bool> _confirmDiscard() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _bg,
        title: const Text('Discard changes?', style: TextStyle(color: Colors.white)),
        content: const Text('Your item selection changes will be lost.',
            style: TextStyle(color: Colors.white70)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep editing')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Discard', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    return ok == true;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmDiscard() && context.mounted) Navigator.of(context).pop();
      },
      child: Scaffold(
        backgroundColor: _bg,
        appBar: AppBar(
          backgroundColor: _bg,
          foregroundColor: Colors.white,
          elevation: 0,
          title: const Text('Kiosk Items', style: TextStyle(fontWeight: FontWeight.bold)),
          actions: [
            if (_dirty)
              IconButton(
                tooltip: 'Undo changes',
                icon: const Icon(Icons.undo),
                onPressed: () => setState(() => _selected
                  ..clear()
                  ..addAll(widget.initial)),
              ),
          ],
        ),
        floatingActionButton: _items == null
            ? null
            : FloatingActionButton.extended(
                key: const ValueKey('kiosk_items_done'),
                backgroundColor: _accent,
                foregroundColor: Colors.white,
                onPressed: () => Navigator.of(context).pop(_selected),
                icon: const Icon(Icons.check),
                label: Text('Done (${_selected.length})'),
              ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: _body(),
            ),
          ),
        ),
      ),
    );
  }

  Widget _body() {
    if (_error != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: ErrorPanel(
            dark: true,
            audience: ErrorAudience.staff,
            title: "Couldn't load the items",
            error: AppError.from(_error),
            onRetry: _load,
          ),
        ),
      );
    }
    final items = _items;
    if (items == null) {
      return const Center(
        child: CircularProgressIndicator(valueColor: AlwaysStoppedAnimation<Color>(_accent)),
      );
    }

    final searching = _query.isNotEmpty;
    final groups = _buildGroups(items);
    final rows = _flatten(groups, searching);
    final catKeys = [
      for (final d in groups)
        for (final c in d.categories) _catKey(c),
    ];
    final allCatsCollapsed = catKeys.isNotEmpty && catKeys.every(_collapsed.contains);
    final picked = items.where((i) => _selected.contains(i.barcode)).length;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: TextField(
            controller: _searchController,
            style: const TextStyle(color: Colors.white),
            onChanged: (v) => setState(() => _query = v.trim()),
            decoration: InputDecoration(
              hintText: 'Search items…',
              hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.4)),
              prefixIcon: const Icon(Icons.search, color: Colors.white54),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear, color: Colors.white54),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _query = '');
                      },
                    ),
              filled: true,
              fillColor: Colors.white.withValues(alpha: 0.05),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.15)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: const BorderSide(color: _accent, width: 1.5),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 4, 4),
          child: Row(
            children: [
              Expanded(
                child: Text('$picked of ${items.length} items on this kiosk',
                    style: const TextStyle(color: Colors.white54, fontSize: 12)),
              ),
              TextButton.icon(
                onPressed: searching || catKeys.isEmpty
                    ? null
                    : () => setState(() => allCatsCollapsed
                        ? _collapsed.removeWhere((k) => k.startsWith('cat_'))
                        : _collapsed.addAll(catKeys)),
                style: TextButton.styleFrom(foregroundColor: Colors.white70),
                icon: Icon(allCatsCollapsed ? Icons.unfold_more : Icons.unfold_less, size: 18),
                label: Text(allCatsCollapsed ? 'Expand all' : 'Collapse all',
                    style: const TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ),
        Expanded(
          child: rows.isEmpty
              ? const Center(
                  child: Text('No items match your search.', style: TextStyle(color: Colors.white54)),
                )
              : ListView.builder(
                  // Room so the Done button never covers the last row.
                  padding: const EdgeInsets.only(bottom: 96),
                  itemCount: rows.length,
                  itemBuilder: (context, i) => rows[i](searching),
                ),
        ),
      ],
    );
  }

  static String _deptKey(_DeptGroup g) => 'dept_${g.department?.deptId ?? g.department?.id ?? -1}';
  static String _catKey(_CatGroup g) => 'cat_${g.categoryId}';

  /// Department → Category → items as one flat, virtualized row list; rows
  /// of collapsed sections are left out (search forces everything open).
  List<Widget Function(bool searching)> _flatten(List<_DeptGroup> groups, bool searching) {
    final rows = <Widget Function(bool)>[];
    for (final dept in groups) {
      final dKey = _deptKey(dept);
      rows.add((s) => _DeptHeader(
            key: ValueKey(dKey),
            title: dept.department?.name ?? 'Other',
            collapsed: !s && _collapsed.contains(dKey),
            onTap: s ? null : () => _toggleCollapsed(dKey),
          ));
      if (!searching && _collapsed.contains(dKey)) continue;
      for (final cat in dept.categories) {
        final cKey = _catKey(cat);
        rows.add((s) {
          final count = cat.items.where((i) => _selected.contains(i.barcode)).length;
          return _CatHeader(
            key: ValueKey(cKey),
            title: cat.category?.name ?? 'Uncategorized',
            selected: count,
            total: cat.items.length,
            collapsed: !s && _collapsed.contains(cKey),
            onTap: s ? null : () => _toggleCollapsed(cKey),
            onSelectAll: (select) => _setItems(cat.items, select),
          );
        });
        if (!searching && _collapsed.contains(cKey)) continue;
        for (final item in cat.items) {
          rows.add((_) => _ItemTile(
                key: ValueKey(item.barcode),
                item: item,
                selected: _selected.contains(item.barcode),
                onChanged: (v) => _setItems([item], v),
              ));
        }
      }
    }
    return rows;
  }

  /// Same grouping and ordering as the Menu Visibility screen.
  List<_DeptGroup> _buildGroups(List<ItemModel> all) {
    final q = _query.toLowerCase();
    final filtered = q.isEmpty
        ? all
        : all
            .where((it) => it.name.toLowerCase().contains(q) || it.barcode.toLowerCase().contains(q))
            .toList();

    final catById = {for (final c in _categories) (c.categoryId ?? c.id): c};
    final deptById = {for (final d in _departments) (d.deptId ?? d.id): d};

    final byCategory = <int, List<ItemModel>>{};
    for (final it in filtered) {
      byCategory.putIfAbsent(it.categoryId, () => []).add(it);
    }

    int deptOf(int catId) =>
        catById[catId]?.departmentId ??
        (byCategory[catId]!.isNotEmpty ? byCategory[catId]!.first.departmentId : 0);

    final catsByDept = <int, List<CategoryModel>>{};
    for (final catId in byCategory.keys) {
      final list = catsByDept.putIfAbsent(deptOf(catId), () => []);
      final cat = catById[catId];
      if (cat != null && !list.contains(cat)) list.add(cat);
    }

    final deptIds = catsByDept.keys.toList()
      ..sort((a, b) => MenuOrdering.compareDepartments(deptById[a], deptById[b]));

    final groups = <_DeptGroup>[];
    for (final deptId in deptIds) {
      final cats = catsByDept[deptId]!..sort(MenuOrdering.compareCategories);
      final catGroups = <_CatGroup>[];
      for (final cat in cats) {
        final items = byCategory[cat.categoryId ?? cat.id] ?? [];
        if (items.isEmpty) continue;
        items.sort(MenuOrdering.compareItems);
        catGroups.add(_CatGroup(category: cat, items: items));
      }
      // Items whose category isn't in the catalog: keep them pickable.
      final known = cats.map((c) => c.categoryId ?? c.id).toSet();
      final orphans = <ItemModel>[
        for (final e in byCategory.entries)
          if (!known.contains(e.key) && deptOf(e.key) == deptId) ...e.value,
      ];
      if (orphans.isNotEmpty) {
        orphans.sort(MenuOrdering.compareItems);
        catGroups.add(_CatGroup(category: null, items: orphans));
      }
      if (catGroups.isNotEmpty) {
        groups.add(_DeptGroup(department: deptById[deptId], categories: catGroups));
      }
    }
    return groups;
  }
}

class _DeptGroup {
  final DepartmentModel? department;
  final List<_CatGroup> categories;
  const _DeptGroup({required this.department, required this.categories});
}

class _CatGroup {
  final CategoryModel? category;
  final List<ItemModel> items;
  const _CatGroup({required this.category, required this.items});
  int get categoryId => category?.categoryId ?? category?.id ?? -1;
}

class _DeptHeader extends StatelessWidget {
  final String title;
  final bool collapsed;
  final VoidCallback? onTap;

  const _DeptHeader({super.key, required this.title, required this.collapsed, this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
        child: Row(
          children: [
            Expanded(
              child: Text(title,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
            ),
            if (onTap != null)
              Icon(collapsed ? Icons.expand_more : Icons.expand_less, color: Colors.white70),
          ],
        ),
      ),
    );
  }
}

/// Collapsible category header with a select-all checkbox.
class _CatHeader extends StatelessWidget {
  final String title;
  final int selected;
  final int total;
  final bool collapsed;
  final VoidCallback? onTap;
  final ValueChanged<bool> onSelectAll;

  const _CatHeader({
    super.key,
    required this.title,
    required this.selected,
    required this.total,
    required this.collapsed,
    required this.onSelectAll,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final bool? triState = selected == 0 ? false : (selected == total ? true : null);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title.toUpperCase(),
                style: TextStyle(
                  color: Colors.amber.withValues(alpha: 0.9),
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.8,
                ),
              ),
            ),
            Text('$selected/$total', style: const TextStyle(color: Colors.white38, fontSize: 12)),
            Checkbox(
              value: triState,
              tristate: true,
              activeColor: _accent,
              checkColor: Colors.white,
              side: const BorderSide(color: Colors.white54),
              // Not all selected → select all; else clear the category.
              onChanged: (_) => onSelectAll(triState != true),
            ),
            if (onTap != null)
              Icon(collapsed ? Icons.expand_more : Icons.expand_less, color: Colors.white38, size: 20),
          ],
        ),
      ),
    );
  }
}

class _ItemTile extends StatelessWidget {
  final ItemModel item;
  final bool selected;
  final ValueChanged<bool> onChanged;

  const _ItemTile({super.key, required this.item, required this.selected, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return CheckboxListTile(
      value: selected,
      activeColor: _accent,
      checkColor: Colors.white,
      side: const BorderSide(color: Colors.white54),
      controlAffinity: ListTileControlAffinity.trailing,
      onChanged: (v) => onChanged(v ?? false),
      secondary: SizedBox(
        width: 44,
        height: 44,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: _Thumbnail(url: item.displayImage),
        ),
      ),
      title: Row(
        children: [
          Flexible(child: Text(item.name, style: const TextStyle(color: Colors.white, fontSize: 14))),
          if (item.isStaffOnly) ...[
            const SizedBox(width: 6),
            const Tooltip(
              message: 'Staff-only item',
              child: Icon(Icons.badge, size: 16, color: Colors.amber),
            ),
          ],
        ],
      ),
      subtitle: Text('₱${item.price.toStringAsFixed(2)}',
          style: const TextStyle(color: Colors.white54, fontSize: 12)),
    );
  }
}

/// Lazy item thumbnail (only built when its row scrolls into view).
class _Thumbnail extends StatelessWidget {
  final String? url;

  const _Thumbnail({required this.url});

  @override
  Widget build(BuildContext context) {
    if (url == null) return _placeholder();
    return Image.network(
      ItemNetworkImage.resolve(url!, ItemImageSize.thumb),
      fit: BoxFit.cover,
      cacheWidth: 96,
      cacheHeight: 96,
      filterQuality: FilterQuality.low,
      gaplessPlayback: true,
      errorBuilder: (context, error, stack) => _placeholder(),
    );
  }

  Widget _placeholder() => Container(
        color: Colors.white.withValues(alpha: 0.06),
        child: const Icon(Icons.fastfood, color: Colors.white24, size: 20),
      );
}
