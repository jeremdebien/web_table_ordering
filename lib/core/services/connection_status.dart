import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Live-updates connection to the POS server (Supabase realtime socket).
///
/// `null` until the socket has opened or failed once, `true` while open,
/// `false` after it closed or errored. The realtime client reconnects on its
/// own, so this flips back to `true` without any action from the app.
class ConnectionStatus {
  ConnectionStatus._();

  static final ValueNotifier<bool?> live = ValueNotifier<bool?>(null);

  static bool _attached = false;

  /// Hooks the realtime socket callbacks. Call once after `Supabase.initialize`.
  static void attach(SupabaseClient client) {
    if (_attached) return;
    _attached = true;
    final socket = client.realtime;
    socket.onOpen(() => live.value = true);
    socket.onClose((_) => live.value = false);
    socket.onError((_) => live.value = false);
  }
}
