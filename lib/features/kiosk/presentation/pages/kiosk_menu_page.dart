import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/di/injection_container.dart' as di;
import '../../../../core/services/reload_signal_service.dart';
import '../../../menu/presentation/pages/menu_page.dart';
import '../../../orders/presentation/bloc/cart_bloc.dart';
import '../../../auth/presentation/access_guard.dart';
import '../../data/kiosk_settings_repository.dart';
import '../widgets/kiosk_checkout_dialog.dart';
import 'kiosk_settings_page.dart';

/// Android self-order kiosk home (`main_kiosk.dart` → `/`). Hosts the menu in
/// kiosk mode and returns to a fresh state after each order, or after the
/// device is left idle with items in the cart (after an "Are you still
/// there?" countdown). Five quick taps in the top-right corner open the
/// PIN-gated Device settings.
class KioskMenuPage extends StatefulWidget {
  const KioskMenuPage({super.key});

  @override
  State<KioskMenuPage> createState() => _KioskMenuPageState();
}

class _KioskMenuPageState extends State<KioskMenuPage> {
  static const _successDuration = Duration(seconds: 4);
  static const _secretTaps = 5;
  static const _secretWindow = Duration(seconds: 3);

  final _settings = di.sl<KioskSettingsRepository>();
  final List<DateTime> _cornerTaps = [];
  // Device settings or the idle prompt is open: don't start another reset.
  bool _paused = false;

  Timer? _idleTimer;
  Timer? _successTimer;
  KioskOrderResult? _placed;
  // Bumped on every reset so the menu rebuilds from scratch (search, scroll).
  int _session = 0;
  StreamSubscription<void>? _reloadSub;

  @override
  void initState() {
    super.initState();
    _resetCart();
    // Staff "Reload all devices": the app re-fetches the masterfile; drop the
    // current cart so no line points at a removed or repriced item.
    _reloadSub = di.sl<ReloadSignalService>().signals.listen((_) => _onReloadSignal());
  }

  @override
  void dispose() {
    _reloadSub?.cancel();
    _idleTimer?.cancel();
    _successTimer?.cancel();
    super.dispose();
  }

  void _resetCart() => context.read<CartBloc>().add(ResetCart());

  void _onActivity() {
    _idleTimer?.cancel();
    final seconds = _settings.current.idleResetSeconds;
    if (seconds <= 0 || _paused) return;
    _idleTimer = Timer(Duration(seconds: seconds), _onIdle);
  }

  Future<void> _onIdle() async {
    if (!mounted || _placed != null || _paused) return;
    if (context.read<CartBloc>().state.items.isEmpty) return;
    _paused = true;
    final stillHere = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _StillThereDialog(),
    );
    _paused = false;
    if (!mounted) return;
    if (stillHere == true) {
      _onActivity();
      return;
    }
    // Close any open sheet/dialog left by the previous customer.
    Navigator.of(context).popUntil((route) => route.isFirst);
    _startFresh();
  }

  /// Hidden entry: [_secretTaps] taps in the corner within [_secretWindow],
  /// then a PIN from a user allowed to curate the menu.
  void _onCornerTap() {
    final now = DateTime.now();
    _cornerTaps
      ..add(now)
      ..removeWhere((t) => now.difference(t) > _secretWindow);
    if (_cornerTaps.length < _secretTaps) return;
    _cornerTaps.clear();
    guardWebAction(
      context,
      accessKey: 'web_menu_curation',
      actionName: 'Device settings',
      onGranted: _openSettings,
    );
  }

  Future<void> _openSettings() async {
    _paused = true;
    _idleTimer?.cancel();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const KioskSettingsPage()),
    );
    _paused = false;
    if (mounted) _onActivity();
  }

  void _onReloadSignal() {
    if (!mounted) return;
    _idleTimer?.cancel();
    Navigator.of(context).popUntil((route) => route.isFirst);
    _startFresh();
  }

  void _onOrderPlaced(KioskOrderResult result) {
    _idleTimer?.cancel();
    setState(() => _placed = result);
    _successTimer?.cancel();
    _successTimer = Timer(_successDuration, _startFresh);
  }

  void _startFresh() {
    if (!mounted) return;
    _successTimer?.cancel();
    _resetCart();
    setState(() {
      _placed = null;
      _session++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final placed = _placed;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _onActivity(),
      child: Stack(
        children: [
          MenuPage(
            key: ValueKey(_session),
            kiosk: true,
            onKioskOrderPlaced: _onOrderPlaced,
          ),
          if (placed != null)
            Positioned.fill(
              child: _OrderPlacedScreen(result: placed, onDone: _startFresh),
            ),
          // Invisible corner for the Device settings gesture; above the menu
          // so it works in every menu state (loading, error, empty).
          Positioned(
            top: 0,
            right: 0,
            child: GestureDetector(
              key: const ValueKey('kiosk_settings_corner'),
              behavior: HitTestBehavior.opaque,
              onTap: _onCornerTap,
              child: const SizedBox(width: 72, height: 72),
            ),
          ),
        ],
      ),
    );
  }
}

/// "Are you still there?" with a countdown. Pops true if the customer taps
/// to continue, false when time runs out.
class _StillThereDialog extends StatefulWidget {
  const _StillThereDialog();

  @override
  State<_StillThereDialog> createState() => _StillThereDialogState();
}

class _StillThereDialogState extends State<_StillThereDialog> {
  static const _seconds = 15;
  int _left = _seconds;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      if (_left <= 1) {
        t.cancel();
        Navigator.of(context).pop(false);
        return;
      }
      setState(() => _left--);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: const Color(0xFF121212),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Are you still there?',
              style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold, fontFamily: 'PTSerif'),
            ),
            const SizedBox(height: 12),
            Text(
              'Your order will be cleared in $_left seconds.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 15),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              key: const ValueKey('kiosk_still_here'),
              onPressed: () => Navigator.of(context).pop(true),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFC5A880),
                foregroundColor: Colors.black,
                padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              child: const Text("I'm still here", style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }
}

class _OrderPlacedScreen extends StatelessWidget {
  final KioskOrderResult result;
  final VoidCallback onDone;

  const _OrderPlacedScreen({required this.result, required this.onDone});

  static const _gold = Color(0xFFC5A880);

  /// Shown to every kiosk order. A constant for now; move it to `app_config`
  /// if stores need different times.
  static const _servingTime = '15–20 mins';

  @override
  Widget build(BuildContext context) {
    // Most to least important: confirmation → table → wait time → thanks →
    // how to leave this screen.
    return Material(
      color: const Color(0xFF121212),
      child: InkWell(
        onTap: onDone,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(32, 32, 32, 24),
            child: Column(
              children: [
                const Spacer(),
                const Icon(Icons.check_circle_rounded, color: _gold, size: 96),
                const SizedBox(height: 20),
                const Text(
                  'Order Sent!',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 30,
                    fontWeight: FontWeight.bold,
                    fontFamily: 'PTSerif',
                  ),
                ),
                const SizedBox(height: 24),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(40),
                    border: Border.all(color: _gold, width: 1.5),
                  ),
                  child: Text(
                    'Table ${result.tableName}',
                    style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(height: 16),
                const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.schedule_rounded, color: _gold, size: 20),
                    SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        'Will be served in $_servingTime',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: _gold, fontSize: 18, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  result.customerName.isEmpty ? 'Thank you!' : 'Thank you, ${result.customerName}.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 15),
                ),
                const Spacer(),
                Text(
                  'Tap anywhere to start a new order',
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.4), fontSize: 13),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
