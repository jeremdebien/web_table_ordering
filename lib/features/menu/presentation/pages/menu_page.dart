import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:web_table_ordering/features/kiosk/presentation/widgets/kiosk_checkout_dialog.dart';
import 'package:web_table_ordering/features/menu/presentation/bloc/menu_bloc.dart';
import 'package:web_table_ordering/features/orders/presentation/bloc/cart_bloc.dart';
import 'package:web_table_ordering/features/table/presentation/bloc/table_bloc.dart';
import '../../../../core/config/brand_config.dart';
import '../../../../core/di/injection_container.dart';
import '../../../../core/router/staff_routes.dart';
import '../../../../core/utils/splash_dismisser.dart';
import '../../../auth/presentation/bloc/auth_bloc.dart';
import '../../data/datasources/menu_data_source.dart';
import '../../data/models/instruction_group_model.dart';
import '../../data/models/option_group_model.dart';
import '../../data/models/item_model.dart';
import '../../../../features/orders/presentation/widgets/cart_summary.dart';
import '../widgets/menu_item_card.dart';
import '../widgets/add_item_bottom_sheet.dart';

class MenuPage extends StatefulWidget {
  /// Android self-order kiosk: no table context, no nickname prompt. The table
  /// and customer name are asked for at checkout (see KioskCheckoutDialog).
  final bool kiosk;

  /// Kiosk: called after an order is placed, to show the success screen.
  final ValueChanged<KioskOrderResult>? onKioskOrderPlaced;

  const MenuPage({super.key, this.kiosk = false, this.onKioskOrderPlaced});

  @override
  State<MenuPage> createState() => _MenuPageState();
}

class _MenuPageState extends State<MenuPage> {
  // When true, a guest can only start ordering once the table already has a
  // sales order open (created by staff). Hardcoded for now.
  static const bool _requireSalesOrder = false;

  String _searchQuery = '';
  int? _selectedSearchCategoryId;
  final TextEditingController _searchController = TextEditingController();
  Timer? _debounceTimer;

  // Guards against opening more than one "Add Item" sheet from rapid taps.
  bool _isAddItemSheetOpen = false;
  // Same guard for the nickname dialog (auto prompt + manual edit).
  bool _isNicknamePromptOpen = false;
  // Staff logged in: the name is asked once per menu open (blank), so an order
  // placed for another customer never reuses the previous customer's name.
  bool _staffPromptShown = false;
  // Per-item cache of special-instruction groups (page lifetime).
  final Map<String, List<InstructionGroup>> _instructionCache = {};
  // Per-item cache of POS customization option groups (page lifetime).
  final Map<String, List<OptionGroup>> _customizationCache = {};

  AssetImage get _heroImage => BrandConfig.current.menuHeroImage;
  // Hero height / width, read from the decoded asset so the header follows
  // whatever image is used. Null until the image has been decoded.
  double? _heroAspect;
  ImageStream? _heroStream;
  late final ImageStreamListener _heroListener = ImageStreamListener((info, _) {
    if (!mounted) return;
    setState(() => _heroAspect = info.image.height / info.image.width);
  });

  @override
  void initState() {
    super.initState();
    _heroStream = _heroImage.resolve(ImageConfiguration.empty)..addListener(_heroListener);
    if (widget.kiosk) return;
    // Before the first load, so staff never see a device-filtered list first.
    context.read<CartBloc>().add(SetShowAllOrders(_canViewAllOrders(context.read<AuthBloc>().state)));
    _loadActiveOrder();
    _loadNickname();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncStaffMode(context.read<AuthBloc>().state);
      _maybePromptNickname(context.read<CartBloc>().state);
    });
  }

  bool get _isStaff => !widget.kiosk && context.read<AuthBloc>().state is AuthAuthenticated;

  /// Access key (POS User Access > Web Table Ordering) that lets a logged-in
  /// staff member see and punch staff-only items.
  static const String _staffItemsAccessKey = 'web_staff_only_items';

  static bool _canSeeStaffItems(AuthState auth) =>
      auth is AuthAuthenticated && auth.user.hasAccess(_staffItemsAccessKey);

  /// Access key that lets staff see every order line on the table, not just
  /// the ones placed from this device.
  static const String _viewAllOrdersAccessKey = 'web_view_all_table_orders';

  static bool _canViewAllOrders(AuthState auth) =>
      auth is AuthAuthenticated && auth.user.hasAccess(_viewAllOrdersAccessKey);

  bool get _showStaffItems => !widget.kiosk && _canSeeStaffItems(context.read<AuthBloc>().state);

  void _syncStaffMode(AuthState auth) {
    if (widget.kiosk) return;
    context.read<MenuBloc>().add(SetStaffMode(_canSeeStaffItems(auth)));
    final tableState = context.read<TableBloc>().state;
    context.read<CartBloc>().add(SetShowAllOrders(
          _canViewAllOrders(auth),
          tableId: tableState is TableLoaded ? tableState.table.tableId : null,
        ));
  }

  void _maybePromptNickname(CartState state) {
    if (!state.nicknameLoaded) return;
    if (_isStaff) {
      if (_staffPromptShown) return;
      _staffPromptShown = true;
      _showNicknamePrompt(context, forceNew: true, previousName: state.nickname);
    } else if (state.nickname.isEmpty) {
      _showNicknamePrompt(context);
    }
  }

  void _onSearchChanged(String value) {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      setState(() {
        _searchQuery = value.trim();
        if (_searchQuery.isEmpty) {
          _selectedSearchCategoryId = null;
        }
      });
    });
  }

  void _clearSearch() {
    _debounceTimer?.cancel();
    setState(() {
      _searchQuery = '';
      _selectedSearchCategoryId = null;
      _searchController.clear();
    });
  }

  void _loadNickname() {
    context.read<CartBloc>().add(LoadNickname());
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _heroStream?.removeListener(_heroListener);
    _searchController.dispose();
    super.dispose();
  }

  void _loadActiveOrder() {
    final tableState = context.read<TableBloc>().state;
    if (tableState is TableLoaded) {
      context.read<CartBloc>().add(LoadActiveOrder(tableState.table.tableId));
    }
  }

  @override
  Widget build(BuildContext context) {
    return SplashDismisser(
      precache: _heroImage,
      child: MultiBlocListener(
        listeners: [
        BlocListener<TableBloc, TableState>(
          listenWhen: (previous, current) => !widget.kiosk,
          listener: (context, state) {
            if (state is TableLoaded) {
              context.read<CartBloc>().add(LoadActiveOrder(state.table.tableId));
            }
          },
        ),
        // Staff login/logout: toggle staff-only items and the name prompt.
        BlocListener<AuthBloc, AuthState>(
          listenWhen: (previous, current) =>
              !widget.kiosk &&
              ((previous is AuthAuthenticated) != (current is AuthAuthenticated) ||
                  _canSeeStaffItems(previous) != _canSeeStaffItems(current) ||
                  _canViewAllOrders(previous) != _canViewAllOrders(current)),
          listener: (context, auth) {
            _syncStaffMode(auth);
            _maybePromptNickname(context.read<CartBloc>().state);
          },
        ),
      ],
      child: Scaffold(
        backgroundColor: const Color(0xFFFAF7F2),
        body: BlocListener<CartBloc, CartState>(
          // Only prompt once the stored nickname has been loaded; keying off
          // deviceId raced with LoadActiveOrder and re-prompted on reload.
          listenWhen: (previous, current) =>
              !widget.kiosk &&
              (previous.nickname != current.nickname || previous.nicknameLoaded != current.nicknameLoaded),
          listener: (context, state) => _maybePromptNickname(state),
          child: Column(
            children: [
              Expanded(
                child: BlocBuilder<CartBloc, CartState>(
                  // Only these fields drive this subtree. Cart item changes are
                  // handled by the separate builder in the bottom "View Order"
                  // bar, so adding items no longer rebuilds the whole menu grid
                  // or re-runs the search filter.
                  buildWhen: (prev, curr) =>
                      prev.paymentStatus != curr.paymentStatus ||
                      prev.salesOrderId != curr.salesOrderId ||
                      prev.status != curr.status ||
                      prev.nickname != curr.nickname ||
                      prev.allowOrderWhenBilled != curr.allowOrderWhenBilled,
                  builder: (context, cartState) {
                    // Tempo billed: block ordering unless the store allows it
                    // (app_config 'allow_order_when_billed').
                    if (cartState.paymentStatus == 1 && !cartState.allowOrderWhenBilled) {
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20.0),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(
                                Icons.receipt_long,
                                size: 80,
                                color: Colors.black,
                              ),
                              const SizedBox(height: 20),
                              const Text(
                                "You can't order since you request for a bill.",
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 20),
                              ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.black,
                                  foregroundColor: Colors.white,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                                onPressed: () {
                                  final tableState = context.read<TableBloc>().state;
                                  if (tableState is TableLoaded) {
                                    context.read<CartBloc>().add(
                                      EnableOrdering(tableState.table.tableId),
                                    );
                                  }
                                },
                                child: const Text('Enable ordering again?'),
                              ),
                            ],
                          ),
                        ),
                      );
                    }

                    // Block ordering until the table has a sales order open.
                    // Only decide once the active order has been loaded, so we
                    // don't flash this over a table that actually has an order.
                    final orderLoaded =
                        cartState.status == CartStatus.success || cartState.status == CartStatus.submitted;
                    if (_requireSalesOrder && orderLoaded && cartState.salesOrderId == null) {
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20.0),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: const [
                              Icon(
                                Icons.table_restaurant,
                                size: 80,
                                color: Colors.black,
                              ),
                              SizedBox(height: 20),
                              Text(
                                "Ordering isn't available yet.\nPlease ask our staff to open your table first.",
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }

                    return BlocBuilder<MenuBloc, MenuState>(
                      builder: (context, state) {
                        if (state is MenuLoading) {
                          return const Center(
                            child: CircularProgressIndicator(),
                          );
                        }
                        if (state is MenuError) {
                          return Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.wifi_off_rounded, size: 48, color: Colors.black54),
                                  const SizedBox(height: 12),
                                  const Text(
                                    'Could not load the menu.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                                  ),
                                  const SizedBox(height: 6),
                                  const Text(
                                    'Please check that you are connected to the store Wi-Fi (with Mobile Data / VPN turned off) and try again.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(fontSize: 13.5, color: Colors.black54),
                                  ),
                                  const SizedBox(height: 16),
                                  ElevatedButton.icon(
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: const Color(0xFF1A1A1A),
                                      foregroundColor: Colors.white,
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                    ),
                                    onPressed: () => context.read<MenuBloc>().add(LoadMenu()),
                                    icon: const Icon(Icons.refresh, size: 18),
                                    label: const Text('Retry'),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }
                        // Nothing visible (e.g. an active menu group with no
                        // items enabled): the layout below assumes at least
                        // one category, so show a message instead.
                        if (state is MenuLoaded && state.categories.isEmpty) {
                          return GestureDetector(
                            // Kiosk: keep staff access reachable without the hero.
                            behavior: HitTestBehavior.opaque,
                            onLongPress: widget.kiosk ? () => context.push('/staff') : null,
                            child: Center(
                            child: Padding(
                              padding: const EdgeInsets.all(20),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Text(
                                    'The menu is not available right now.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(fontSize: 16, color: Colors.grey),
                                  ),
                                  const SizedBox(height: 12),
                                  TextButton(
                                    onPressed: () => context.read<MenuBloc>().add(LoadMenu()),
                                    child: const Text('Retry'),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          );
                        }
                        if (state is MenuLoaded) {
                          final isSearching = _searchQuery.isNotEmpty;
                          final query = _searchQuery.toLowerCase();

                          // Single O(N) pass over items to pre-compute search matches and category counts
                          final List<dynamic> allMatchedItems = [];
                          final Map<int, List<dynamic>> matchedItemsByCat = {};

                          if (isSearching) {
                            for (final item in state.items) {
                              if (item.name.toLowerCase().contains(query)) {
                                allMatchedItems.add(item);
                                (matchedItemsByCat[item.categoryId] ??= [])
                                    .add(item);
                              }
                            }
                          }

                          // Filter categories that have matching items when searching
                          final matchingCategories = isSearching
                              ? state.categories
                                  .where((cat) =>
                                      matchedItemsByCat.containsKey(cat.categoryId))
                                  .toList()
                              : state.categories;

                          // In search mode, if selected category no longer matches, fallback to null (All)
                          final effectiveSearchCatId = (_selectedSearchCategoryId != null &&
                                  matchedItemsByCat.containsKey(_selectedSearchCategoryId))
                              ? _selectedSearchCategoryId
                              : null;

                          // Staff: mark categories that contain staff-only items.
                          final Set<int> staffCategoryIds = _showStaffItems
                              ? {for (final i in state.items) if (i.isStaffOnly) i.categoryId}
                              : const {};

                          final List<dynamic> displayItems;
                          if (isSearching) {
                            if (effectiveSearchCatId == null) {
                              displayItems = allMatchedItems;
                            } else {
                              displayItems =
                                  matchedItemsByCat[effectiveSearchCatId] ?? const [];
                            }
                          } else {
                            displayItems = state.items
                                .where((item) =>
                                    item.categoryId == state.selectedCategoryId)
                                .toList();
                          }

                          // Hero image height derived from the decoded asset's
                          // aspect ratio, capped to 35% of screen height so wide
                          // or square screens (e.g. unfolded Galaxy Z Fold or
                          // desktop mode) don't let the hero fill the whole viewport.
                          final Size screenSize = MediaQuery.of(context).size;
                          final double rawHeroHeight =
                              screenSize.width * (_heroAspect ?? 0);
                          final double heroHeight =
                              rawHeroHeight.clamp(0.0, screenSize.height * 0.35);

                          return CustomScrollView(
                            slivers: [
                              // Collapsing header: hero image scrolls away while
                              // the account icon (toolbar) and the search +
                              // category pills (bottom) stay pinned to the top.
                              SliverAppBar(
                                pinned: true,
                                backgroundColor: const Color(0xFFFAF7F2),
                                surfaceTintColor: Colors.transparent,
                                elevation: 2,
                                automaticallyImplyLeading: false,
                                toolbarHeight: 0,
                                expandedHeight: heroHeight + 134,
                                flexibleSpace: FlexibleSpaceBar(
                                  collapseMode: CollapseMode.parallax,
                                  background: Stack(
                                    children: [
                                      // Kiosk: hidden staff access via a
                                      // long-press on the hero (PIN-gated).
                                      GestureDetector(
                                        onLongPress: widget.kiosk
                                            ? () => context.push('/staff')
                                            : null,
                                        child: Image(
                                          image: _heroImage,
                                          width: double.infinity,
                                          height: double.infinity,
                                          fit: BoxFit.cover,
                                          alignment: Alignment.topCenter,
                                        ),
                                      ),
                                      if (!widget.kiosk)
                                      Positioned(
                                        top: 0,
                                        left: 0,
                                        right: 0,
                                        child: SafeArea(
                                          bottom: false,
                                          child: Padding(
                                            padding: const EdgeInsets.only(
                                              top: 10.0,
                                              left: 20.0,
                                              right: 20.0,
                                            ),
                                            child: Row(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.end,
                                              children: [
                                                // Waiter ordering for a table:
                                                // way back to the staff home.
                                                BlocBuilder<AuthBloc, AuthState>(
                                                  builder: (context, auth) {
                                                    if (auth is! AuthAuthenticated) {
                                                      return const SizedBox.shrink();
                                                    }
                                                    return IconButton(
                                                      tooltip: 'Back to staff',
                                                      style: IconButton.styleFrom(
                                                        backgroundColor: const Color(0xFF121212),
                                                      ),
                                                      icon: const Icon(Icons.arrow_back, color: Colors.white),
                                                      onPressed: () => context.go(staffHomePath),
                                                    );
                                                  },
                                                ),
                                                const Spacer(),
                                                GestureDetector(
                                                  onTap: () => _showNicknamePrompt(
                                                    context,
                                                    initialValue: cartState.nickname,
                                                  ),
                                                  child: Column(
                                                    mainAxisSize: MainAxisSize.min,
                                                    children: [
                                                      const Icon(
                                                        Icons.account_circle,
                                                        color: Colors.white,
                                                        size: 24,
                                                      ),
                                                      if (cartState.nickname.isNotEmpty)
                                                        Text(
                                                          cartState.nickname.toLowerCase(),
                                                          style: const TextStyle(
                                                            color: Colors.white70,
                                                            fontSize: 10,
                                                          ),
                                                          overflow: TextOverflow.ellipsis,
                                                        ),
                                                    ],
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                bottom: PreferredSize(
                                  preferredSize: const Size.fromHeight(134),
                                  child: Container(
                                    decoration: const BoxDecoration(
                                      color: Color(0xFFFAF7F2),
                                      borderRadius: BorderRadius.only(
                                        topLeft: Radius.circular(30),
                                        topRight: Radius.circular(30),
                                      ),
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const SizedBox(height: 14),
                                        // Search Bar with debounced input and instant clear
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 16,
                                          ),
                                          child: Container(
                                            height: 48,
                                            decoration: BoxDecoration(
                                              color: Colors.white,
                                              borderRadius: BorderRadius.circular(
                                                24,
                                              ),
                                              border: Border.all(
                                                color: const Color(
                                                  0xFFC5A880,
                                                ),
                                                width: 1.5,
                                              ),
                                              boxShadow: [
                                                BoxShadow(
                                                  color: Colors.black.withValues(
                                                    alpha: 0.06,
                                                  ),
                                                  blurRadius: 10,
                                                  offset: const Offset(0, 3),
                                                ),
                                              ],
                                            ),
                                            child: TextField(
                                              controller: _searchController,
                                              style: const TextStyle(
                                                fontSize: 14.5,
                                                fontWeight: FontWeight.w500,
                                                color: Color(
                                                  0xFF1A1A1A,
                                                ),
                                              ),
                                              decoration: InputDecoration(
                                                hintText: 'Search menu dishes, drinks…',
                                                hintStyle: TextStyle(
                                                  color: Colors.grey.shade400,
                                                  fontSize: 14,
                                                ),
                                                prefixIcon: const Icon(
                                                  Icons.search_rounded,
                                                  color: Color(
                                                    0xFFC5A880,
                                                  ),
                                                  size: 22,
                                                ),
                                                suffixIcon: _searchController.text.isNotEmpty
                                                    ? GestureDetector(
                                                        onTap: _clearSearch,
                                                        child: const Icon(
                                                          Icons.cancel_rounded,
                                                          color: Colors.black45,
                                                          size: 20,
                                                        ),
                                                      )
                                                    : null,
                                                border: InputBorder.none,
                                                contentPadding: const EdgeInsets.symmetric(
                                                  vertical: 12,
                                                ),
                                              ),
                                              onChanged: _onSearchChanged,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 16),
                                        // Category Pills with smooth AnimatedSize transition
                                        AnimatedSize(
                                          duration: const Duration(
                                            milliseconds: 280,
                                          ),
                                          curve: Curves.easeInOutCubic,
                                          child: matchingCategories.isEmpty && isSearching
                                              ? const SizedBox.shrink()
                                              : SizedBox(
                                                  height: 42,
                                                  child: ListView.builder(
                                                    scrollDirection: Axis.horizontal,
                                                    itemCount: isSearching
                                                        ? matchingCategories.length + 1
                                                        : state.categories.length,
                                                    padding: const EdgeInsets.symmetric(
                                                      horizontal: 16,
                                                    ),
                                                    itemBuilder: (context, index) {
                                                      // In search mode, index 0 is "All (N)"
                                                      if (isSearching && index == 0) {
                                                        final isSelected = effectiveSearchCatId == null;
                                                        return GestureDetector(
                                                          onTap: () {
                                                            setState(() {
                                                              _selectedSearchCategoryId = null;
                                                            });
                                                          },
                                                          child: _buildCategoryChip(
                                                            label: 'All (${allMatchedItems.length})',
                                                            isSelected: isSelected,
                                                          ),
                                                        );
                                                      }

                                                      final category = isSearching
                                                          ? matchingCategories[index - 1]
                                                          : state.categories[index];

                                                      final int categoryMatchCount = isSearching
                                                          ? (matchedItemsByCat[category.categoryId]?.length ?? 0)
                                                          : 0;

                                                      final isSelected = isSearching
                                                          ? effectiveSearchCatId == category.categoryId
                                                          : category.categoryId == state.selectedCategoryId;

                                                      final label = isSearching
                                                          ? '${category.name} ($categoryMatchCount)'
                                                          : category.name;

                                                      return GestureDetector(
                                                        onTap: () {
                                                          if (isSearching) {
                                                            setState(() {
                                                              _selectedSearchCategoryId = category.categoryId;
                                                            });
                                                          } else {
                                                            context.read<MenuBloc>().add(
                                                              SelectCategory(
                                                                category.categoryId ?? 0,
                                                              ),
                                                            );
                                                          }
                                                        },
                                                        child: _buildCategoryChip(
                                                          label: label,
                                                          isSelected: isSelected,
                                                          staff: staffCategoryIds.contains(category.categoryId),
                                                        ),
                                                      );
                                                    },
                                                  ),
                                                ),
                                        ),
                                        const SizedBox(height: 14),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              // Scrolling content: category title + item grid. The grid is a
                              // sliver so only on-screen cards (and their images) are built;
                              // a shrinkWrap grid built every card in the category at once,
                              // which ran iOS Safari out of memory.
                              SliverToBoxAdapter(
                                child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 20,
                                            vertical: 14,
                                          ),
                                          child: AnimatedSwitcher(
                                            duration: const Duration(
                                              milliseconds: 250,
                                            ),
                                            child: Align(
                                              alignment: Alignment.centerLeft,
                                              key: ValueKey(
                                                isSearching
                                                    ? 'search_${effectiveSearchCatId ?? "all"}_${displayItems.length}'
                                                    : 'cat_${state.selectedCategoryId}',
                                              ),
                                              child: Text(
                                                isSearching
                                                    ? (allMatchedItems.isEmpty
                                                        ? 'No Results'
                                                        : (effectiveSearchCatId == null
                                                            ? 'All Results (${allMatchedItems.length})'
                                                            : '${matchingCategories.firstWhere((c) => c.categoryId == effectiveSearchCatId, orElse: () => matchingCategories.first).name} (${displayItems.length})'))
                                                    : (state.categories
                                                        .firstWhere(
                                                          (c) => c.categoryId == state.selectedCategoryId,
                                                          orElse: () => state.categories.first,
                                                        )
                                                        .name),
                                                style: const TextStyle(
                                                  fontSize: 20,
                                                  fontWeight: FontWeight.bold,
                                                  fontFamily: 'PTSerif',
                                                  color: Color(
                                                    0xFF1A1A1A,
                                                  ),
                                                ),
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ),
                                        ),
                              ),
                                        displayItems.isEmpty
                                            ? SliverToBoxAdapter(child: Center(
                                                child: Padding(
                                                  padding: const EdgeInsets.symmetric(
                                                    vertical: 40.0,
                                                  ),
                                                  child: Text(
                                                    isSearching
                                                        ? 'No items found for "$_searchQuery"'
                                                        : 'No items found',
                                                    style: const TextStyle(
                                                      fontSize: 16,
                                                      color: Colors.grey,
                                                    ),
                                                  ),
                                                ),
                                              )
                                            ) : SliverLayoutBuilder(
                                                builder: (context, constraints) {
                                                  // Derive the exact cell ratio
                                                  // from the available width so the
                                                  // image is a perfect square and
                                                  // the fixed text block below fits
                                                  // with no overflow at any width.
                                                  const double hPadding = 16;
                                                  const double crossSpacing = 12;
                                                  // Slightly > the real text block
                                                  // (~100px) to leave a hair of slack.
                                                  const double textBlock = 104;
                                                  // Adaptive columns: 2 on standard
                                                  // phones, 3 on unfolded foldables /
                                                  // tablets (>= 540px), 4 on wide
                                                  // desktop viewports (>= 840px).
                                                  final int columns = constraints.crossAxisExtent >= 840
                                                      ? 4
                                                      : (constraints.crossAxisExtent >= 500 ? 3 : 2);
                                                  final double itemWidth =
                                                      (constraints.crossAxisExtent -
                                                              hPadding * 2 -
                                                              crossSpacing * (columns - 1)) /
                                                          columns;
                                                  final double ratio = itemWidth /
                                                      (itemWidth + textBlock);
                                                  return SliverPadding(
                                                    padding: const EdgeInsets.symmetric(horizontal: hPadding),
 sliver: SliverGrid(
 gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                                      crossAxisCount: columns,
                                                      childAspectRatio: ratio,
                                                      crossAxisSpacing: crossSpacing,
                                                      mainAxisSpacing: 12,
                                                    ),
                                                    delegate: SliverChildBuilderDelegate(
 childCount: displayItems.length,
 (context, index) {
                                                      final item = displayItems[index];
                                                      return MenuItemCard(
                                                        item: item,
                                                        showStaffBadge: _showStaffItems && item.isStaffOnly == true,
                                                        unavailableReason: state.unavailableReason(item),
                                                        onTap: () => _showAddItemConfirmation(
                                                          context,
                                                          item,
                                                        ),
                                                      );
                                                    },
 ),
 ),
 );
 },
 ),
                              const SliverToBoxAdapter(child: SizedBox(height: 20)),
                            ],
                          );
                        }
                        return const SizedBox.shrink();
                      },
                    );
                  },
                ),
              ),
              // Fixed bottom "View Order" bar
              BlocBuilder<CartBloc, CartState>(
                builder: (context, state) {
                  if (state.items.isEmpty) return const SizedBox.shrink();
                  final totalCount = state.items.fold(
                    0,
                    (sum, item) => sum + item.quantity,
                  );
                  final subtotal = state.totalAmount;
                  final totalAmountWithService = subtotal + state.serviceChargeFor(subtotal);
                  final hasNewDrafts = state.newOrders.isNotEmpty;
                  final draftCount = state.newOrdersCount;
                  final submittedCount = totalCount - draftCount;

                  return GestureDetector(
                    onTap: () => _showOrderSummary(context),
                    child: Container(
                      height: 68,
                      margin: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      decoration: BoxDecoration(
                        color: const Color(0xFF141414),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: hasNewDrafts
                              ? const Color(0xFFC5A880)
                              : Colors.white.withValues(alpha: 0.1),
                          width: hasNewDrafts ? 1.5 : 1.0,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.35),
                            blurRadius: 18,
                            offset: const Offset(0, 6),
                          ),
                        ],
                      ),
                      child: Row(
                        children: [
                          Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Container(
                                width: 40,
                                height: 40,
                                decoration: BoxDecoration(
                                  color: hasNewDrafts
                                      ? const Color(0xFFC5A880).withValues(alpha: 0.2)
                                      : Colors.white.withValues(alpha: 0.1),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  hasNewDrafts
                                      ? Icons.shopping_cart_outlined
                                      : Icons.receipt_long_outlined,
                                  color: hasNewDrafts ? const Color(0xFFE8D5B5) : Colors.white,
                                  size: 22,
                                ),
                              ),
                              Positioned(
                                top: -2,
                                right: -2,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: hasNewDrafts ? const Color(0xFFC5A880) : const Color(0xFF2E7D32),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: const Color(0xFF141414), width: 1.5),
                                  ),
                                  constraints: const BoxConstraints(
                                    minWidth: 18,
                                    minHeight: 18,
                                  ),
                                  child: Text(
                                    hasNewDrafts ? '$draftCount' : '$submittedCount',
                                    style: TextStyle(
                                      color: hasNewDrafts ? Colors.black : Colors.white,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w800,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        hasNewDrafts ? 'Review Cart & Send' : 'Table Orders',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 15,
                                          fontWeight: FontWeight.bold,
                                          letterSpacing: 0.2,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                      decoration: BoxDecoration(
                                        color: hasNewDrafts
                                            ? const Color(0xFFC5A880)
                                            : const Color(0xFF2E7D32),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        hasNewDrafts ? 'NOT SENT' : 'IN KITCHEN',
                                        style: TextStyle(
                                          color: hasNewDrafts ? Colors.black : Colors.white,
                                          fontSize: 9,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: 0.3,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  hasNewDrafts
                                      ? (submittedCount > 0
                                          ? '$draftCount in cart • $submittedCount in kitchen'
                                          : '$draftCount ${draftCount == 1 ? 'item' : 'items'} ready to send')
                                      : '$submittedCount ${submittedCount == 1 ? 'item' : 'items'} sent to kitchen',
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.7),
                                    fontSize: 12,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ],
                            ),
                          ),
                          Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                'Total (incl. tax)',
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.6),
                                  fontSize: 10.5,
                                ),
                              ),
                              Text(
                                '₱${totalAmountWithService.toStringAsFixed(2)}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 16.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(width: 10),
                          Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              color: hasNewDrafts ? const Color(0xFFC5A880) : Colors.white.withValues(alpha: 0.15),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.arrow_forward_rounded,
                              color: hasNewDrafts ? Colors.black : Colors.white,
                              size: 18,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }

  Future<void> _showOrderSummary(BuildContext context) async {
    final result = await showModalBottomSheet<KioskOrderResult>(
      context: context,
      isScrollControlled: true,
      enableDrag: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      // Full width (overrides Material 3's 640px sheet cap).
      constraints: const BoxConstraints(),
      builder: (context) {
        // Sized to its items, capped at 90% of the screen.
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.9,
          ),
          child: CartSummary(kiosk: widget.kiosk),
        );
      },
    );
    if (result != null) {
      _clearSearch();
      widget.onKioskOrderPlaced?.call(result);
    }
  }

  /// Loads an item's special-instruction groups, caching per item so re-opening
  /// the same item is instant and skips the extra Supabase round-trips.
  /// Errors resolve to an empty list and are not cached (transient failures can
  /// be retried on the next open).
  Future<List<InstructionGroup>> _loadInstructions(dynamic item) {
    final int? categoryId =
        item is ItemModel ? item.categoryId : (item.categoryId as int?);
    final key = '${item.barcode}_${categoryId ?? ''}';
    final cached = _instructionCache[key];
    if (cached != null) return Future.value(cached);
    return sl<MenuDataSource>()
        .getItemInstructions(item.barcode, categoryId: categoryId)
        .then((groups) {
      _instructionCache[key] = groups;
      return groups;
    }).catchError((_) => <InstructionGroup>[]);
  }

  /// Loads an item's POS option groups, cached like [_loadInstructions].
  Future<List<OptionGroup>> _loadCustomization(dynamic item) {
    final String barcode = item.barcode;
    final cached = _customizationCache[barcode];
    if (cached != null) return Future.value(cached);
    return sl<MenuDataSource>().getItemCustomization(barcode).then((groups) {
      _customizationCache[barcode] = groups;
      return groups;
    }).catchError((_) => <OptionGroup>[]);
  }

  void _showAddItemConfirmation(
    BuildContext context,
    dynamic item,
  ) {
    // Cheap insurance against stacking duplicate sheets from rapid taps.
    if (_isAddItemSheetOpen) return;
    _isAddItemSheetOpen = true;

    // Open the sheet immediately; instructions load inside it.
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.5),
      // Full width (overrides Material 3's 640px sheet cap).
      constraints: const BoxConstraints(),
      builder: (_) => AddItemBottomSheet(
        item: item,
        instructionsFuture: _loadInstructions(item),
        customizationFuture: _loadCustomization(item),
      ),
    ).whenComplete(() => _isAddItemSheetOpen = false);
  }

  /// [forceNew]: staff ordering for a customer. Starts blank and cannot be
  /// dismissed; [previousName] is shown as a hint.
  void _showNicknamePrompt(
    BuildContext context, {
    String initialValue = '',
    bool forceNew = false,
    String previousName = '',
  }) {
    if (_isNicknamePromptOpen) return;
    _isNicknamePromptOpen = true;
    final canDismiss = !forceNew && initialValue.isNotEmpty;
    final controller = TextEditingController(text: initialValue);
    final formKey = GlobalKey<FormState>();

    showDialog(
      context: context,
      barrierDismissible: canDismiss,
      builder: (context) {
        return Dialog(
          backgroundColor: const Color(0xFF121212),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: BorderSide(
              color: Colors.white.withValues(alpha: 0.1),
              width: 1.5,
            ),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Padding(
              padding: const EdgeInsets.all(24.0),
              child: Form(
                key: formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: const Color(
                              0xFFC5A880,
                            ).withValues(alpha: 0.1),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.person_pin,
                            color: Color.fromARGB(255, 235, 209, 16),
                            size: 24,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          forceNew
                              ? 'Who is this order for?'
                              : (initialValue.isEmpty ? 'Identify Yourself' : 'Edit Nickname'),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                            fontFamily: 'PTSerif',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text(
                      forceNew
                          ? "Enter the customer's name for this order."
                          : 'Your nickname will be used to label your items in the shared cart.',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.7),
                        fontSize: 13,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 20),
                    TextFormField(
                      controller: controller,
                      textCapitalization: TextCapitalization.words,
                      autofocus: true,
                      style: const TextStyle(color: Colors.white, fontSize: 16),
                      decoration: InputDecoration(
                        hintText: forceNew && previousName.isNotEmpty
                            ? 'Previous: $previousName'
                            : 'e.g. Joshua M.',
                        hintStyle: TextStyle(
                          color: Colors.white.withValues(alpha: 0.3),
                        ),
                        labelText: 'Nickname',
                        labelStyle: const TextStyle(
                          color: Color.fromARGB(255, 235, 209, 16),
                        ),
                        filled: true,
                        fillColor: Colors.white.withValues(alpha: 0.05),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 16,
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(
                            color: Color(0xFFC5A880),
                            width: 1.5,
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(
                            color: Colors.white.withValues(alpha: 0.2),
                          ),
                        ),
                        errorBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(
                            color: Colors.redAccent,
                            width: 1.5,
                          ),
                        ),
                        focusedErrorBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(
                            color: Colors.redAccent,
                            width: 1.5,
                          ),
                        ),
                      ),
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Please enter a nickname';
                        }
                        if (value.trim().length < 2) {
                          return 'Nickname must be at least 2 characters';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 24),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        if (canDismiss)
                          TextButton(
                            onPressed: () => Navigator.pop(context),
                            style: TextButton.styleFrom(
                              foregroundColor: Colors.white.withValues(
                                alpha: 0.6,
                              ),
                            ),
                            child: const Text(
                              'Cancel',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: () {
                            if (formKey.currentState!.validate()) {
                              final nick = controller.text.trim();
                              context.read<CartBloc>().add(
                                UpdateNickname(nick),
                              );
                              Navigator.pop(context);
                            }
                          },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Color.fromARGB(255, 235, 209, 16),
                            foregroundColor: Colors.black,
                            elevation: 0,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 24,
                              vertical: 14,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const Text(
                            'Save Name',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    ).whenComplete(() => _isNicknamePromptOpen = false);
  }

  Widget _buildCategoryChip({
    required String label,
    required bool isSelected,
    bool staff = false,
  }) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      margin: const EdgeInsets.only(right: 10),
      padding: const EdgeInsets.symmetric(
        horizontal: 18,
        vertical: 10,
      ),
      decoration: BoxDecoration(
        color: isSelected ? const Color(0xFF1A1A1A) : const Color(0xFF3A3A3A),
        borderRadius: BorderRadius.circular(22),
        border: isSelected
            ? Border.all(
                color: const Color(0xFFC5A880),
                width: 1.5,
              )
            : Border.all(
                color: Colors.transparent,
                width: 1.5,
              ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(
              alpha: isSelected ? 0.15 : 0.06,
            ),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      alignment: Alignment.center,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (staff) ...[
            const Icon(Icons.badge, size: 14, color: Colors.amber),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
              color: isSelected ? Colors.white : Colors.white70,
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }
}
