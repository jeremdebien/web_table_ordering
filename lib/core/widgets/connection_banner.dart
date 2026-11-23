import 'dart:async';

import 'package:flutter/material.dart';

import '../config/app_variant.dart';
import '../services/connection_status.dart';

/// Slim banner at the top of every screen while the live-updates connection to
/// the POS server is down (G10). Shown only after the drop lasts a few seconds,
/// so a normal reconnect blip doesn't flash it.
class ConnectionBanner extends StatefulWidget {
  final Widget child;

  const ConnectionBanner({super.key, required this.child});

  @override
  State<ConnectionBanner> createState() => _ConnectionBannerState();
}

class _ConnectionBannerState extends State<ConnectionBanner> {
  static const _grace = Duration(seconds: 4);

  Timer? _timer;
  bool _show = false;

  @override
  void initState() {
    super.initState();
    ConnectionStatus.live.addListener(_onChange);
  }

  @override
  void dispose() {
    ConnectionStatus.live.removeListener(_onChange);
    _timer?.cancel();
    super.dispose();
  }

  void _onChange() {
    if (ConnectionStatus.live.value == false) {
      _timer ??= Timer(_grace, () {
        if (mounted && ConnectionStatus.live.value == false) setState(() => _show = true);
      });
    } else {
      _timer?.cancel();
      _timer = null;
      if (_show) setState(() => _show = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final staff = AppVariant.current.isStaffDevice;
    return Stack(
      children: [
        widget.child,
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: IgnorePointer(
            child: AnimatedSlide(
              offset: _show ? Offset.zero : const Offset(0, -1.2),
              duration: const Duration(milliseconds: 250),
              child: SafeArea(
                bottom: false,
                child: Material(
                  color: Colors.transparent,
                  child: Container(
                    margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF2B2B2B),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFFE5A50A)),
                      boxShadow: const [BoxShadow(color: Colors.black38, blurRadius: 10)],
                    ),
                    child: Row(
                      children: [
                        const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFFE5A50A)),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            staff
                                ? 'Reconnecting to the POS server… Live updates are paused. (NET-03)'
                                : 'Reconnecting… Order updates are paused. Check you are on the store Wi-Fi.',
                            style: const TextStyle(color: Colors.white, fontSize: 13, height: 1.3),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
