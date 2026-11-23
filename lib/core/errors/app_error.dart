import '../config/app_variant.dart';

/// Broad class of a failure, decided from the exception (or its `toString()`,
/// which is what the blocs currently keep).
enum AppErrorKind { network, timeout, server, notFound, forbidden, domain, unknown }

/// Who reads the error: a guest at the table, or staff (waiter / kiosk operator).
enum ErrorAudience { guest, staff }

/// A failure translated for people: probable cause, troubleshooting steps per
/// audience, whether retrying makes sense, and a short code staff can quote.
///
/// Built with [AppError.from] for raw exceptions, or one of the named
/// constructors for the app's own guest-facing conditions.
class AppError {
  final AppErrorKind kind;

  /// Short reference shown on screen, e.g. `NET-01`.
  final String code;

  final String guestCause;
  final String staffCause;
  final List<String> guestSteps;
  final List<String> staffSteps;

  /// Whether repeating the same call can reasonably succeed.
  final bool retryable;

  /// Original error text, for staff "Details" only. Never shown to guests.
  final String? raw;

  const AppError({
    required this.kind,
    required this.code,
    required this.guestCause,
    required this.staffCause,
    required this.guestSteps,
    required this.staffSteps,
    required this.retryable,
    this.raw,
  });

  String cause(ErrorAudience a) => a == ErrorAudience.staff ? staffCause : guestCause;
  List<String> steps(ErrorAudience a) => a == ErrorAudience.staff ? staffSteps : guestSteps;

  /// Default audience for this build: staff on kiosk / waiter devices.
  static ErrorAudience get defaultAudience =>
      AppVariant.current.isStaffDevice ? ErrorAudience.staff : ErrorAudience.guest;

  /// Network failures carry no server response, so a retry can't double-write.
  bool get isNoResponse => kind == AppErrorKind.network || kind == AppErrorKind.timeout;

  // ── Raw exceptions ─────────────────────────────────────────────────────────

  static const _guestWifiSteps = [
    'Connect to the store Wi-Fi.',
    'Turn off mobile data and any VPN.',
    'Tap "Try again".',
    'Still not working? Please ask our staff.',
  ];

  static const _staffNetworkSteps = [
    'Check this device is connected to the store Wi-Fi.',
    'Check the POS server is switched on and reachable.',
    'Tap "Try again".',
    'If every device fails, restart the POS server.',
  ];

  /// Classifies [error] (an exception or the message a bloc kept from it).
  factory AppError.from(Object? error) {
    final raw = error?.toString() ?? '';
    final s = raw.toLowerCase();

    if (s.contains('timeoutexception') || s.contains('timed out')) {
      return AppError(
        kind: AppErrorKind.timeout,
        code: 'NET-02',
        guestCause: 'The ordering system took too long to respond. The connection may be weak.',
        staffCause: 'The POS server did not answer in time. Wi-Fi is weak or the server is overloaded.',
        guestSteps: _guestWifiSteps,
        staffSteps: _staffNetworkSteps,
        retryable: true,
        raw: raw,
      );
    }
    // Not a bare "failed to fetch": the datasources wrap every error as
    // "Failed to fetch table: …", which would mark server errors as network.
    if (s.contains('clientexception') ||
        s.contains('typeerror: failed to fetch') ||
        s.contains('xmlhttprequest error') ||
        s.contains('socketexception') ||
        s.contains('connection refused') ||
        s.contains('connection closed') ||
        s.contains('network is unreachable')) {
      return AppError(
        kind: AppErrorKind.network,
        code: 'NET-01',
        guestCause: "Your phone can't reach the restaurant's ordering system. "
            "It's usually not on the store Wi-Fi, or mobile data / VPN is on.",
        staffCause: "This device can't reach the POS server. It's off the store Wi-Fi, "
            'or the POS server is off.',
        guestSteps: _guestWifiSteps,
        staffSteps: _staffNetworkSteps,
        retryable: true,
        raw: raw,
      );
    }
    if (s.contains('status: 401') ||
        s.contains('status: 403') ||
        s.contains('code: 401') ||
        s.contains('code: 403') ||
        s.contains('42501') ||
        s.contains('jwt')) {
      return AppError(
        kind: AppErrorKind.forbidden,
        code: 'AUTH-01',
        guestCause: 'The ordering system refused the request.',
        staffCause: 'The POS server refused the request (permission or key mismatch).',
        guestSteps: const ['Please ask our staff for help.'],
        staffSteps: const [
          'Sign out and sign in again.',
          "Check this user's access level in the POS.",
          "Check the build's server key matches the POS server.",
        ],
        retryable: false,
        raw: raw,
      );
    }
    if (s.contains('pgrst116') || s.contains('0 rows') || s.contains('not found')) {
      return AppError(
        kind: AppErrorKind.notFound,
        code: 'NF-01',
        guestCause: "We couldn't find what you were looking for. It may have been changed or removed.",
        staffCause: 'The record was not found on the POS server. It may have been deleted or renamed.',
        guestSteps: const ['Please ask our staff for help.'],
        staffSteps: const ['Check the table or item still exists in the POS.', 'Refresh and try again.'],
        retryable: false,
        raw: raw,
      );
    }
    if (s.contains('postgrestexception') || s.contains('functionexception') || s.contains('status: 5')) {
      return AppError(
        kind: AppErrorKind.server,
        code: 'SRV-01',
        guestCause: 'The ordering system had a problem handling your request.',
        staffCause: 'The POS server returned an error.',
        guestSteps: const ['Wait a moment, then tap "Try again".', 'Still not working? Please ask our staff.'],
        staffSteps: const [
          'Tap "Try again".',
          'Check the POS server and its database are running.',
          'If it keeps happening, note the error code and details below.',
        ],
        retryable: true,
        raw: raw,
      );
    }
    return AppError(
      kind: AppErrorKind.unknown,
      code: 'ERR-00',
      guestCause: 'Something went wrong.',
      staffCause: 'An unexpected error occurred.',
      guestSteps: const ['Tap "Try again".', 'Still not working? Please ask our staff.'],
      staffSteps: const [
        'Tap "Try again".',
        'Restart the app.',
        'If it keeps happening, note the error code and details below.',
      ],
      retryable: true,
      raw: raw,
    );
  }

  // ── The app's own conditions ───────────────────────────────────────────────

  /// G4 / K3: the POS split this table into several bills.
  const AppError.splitTable()
      : kind = AppErrorKind.domain,
        code = 'ORD-01',
        guestCause = 'This table has been split into separate bills on the POS.',
        staffCause = 'This table has been split into separate bills on the POS.',
        guestSteps = const ['Please ask a staff member to add your order. Your cart is kept.'],
        staffSteps = const ['Add this order from the POS, or merge the bills first.'],
        retryable = false,
        raw = null;

  /// G6 / K3: some cart items went sold out or hidden since they were added.
  const AppError.itemsUnavailable()
      : kind = AppErrorKind.domain,
        code = 'ORD-02',
        guestCause = 'Some items in your cart are no longer available.',
        staffCause = 'Some cart items were sold out or hidden on the POS after they were added.',
        guestSteps = const ['Remove the unavailable items, then send again.'],
        staffSteps = const ['Remove the unavailable items, then send again.'],
        retryable = false,
        raw = null;

  /// G3: the bill has been requested for this table.
  const AppError.billRequested()
      : kind = AppErrorKind.domain,
        code = 'ORD-03',
        guestCause = 'The bill for this table has been requested, so new orders are paused.',
        staffCause = 'The bill for this table has been printed (payment status: billed).',
        guestSteps = const ['Want to order more? Tap "Order more" or ask our staff.'],
        staffSteps = const ['Reopen the order from the POS, or tap "Order more".'],
        retryable = false,
        raw = null;

  /// G12: the menu loaded but nothing is enabled for web ordering.
  const AppError.emptyMenu()
      : kind = AppErrorKind.domain,
        code = 'MNU-01',
        guestCause = "There are no items on the online menu right now.",
        staffCause = 'No items are enabled for web ordering (or the active menu group is empty).',
        guestSteps = const ['Please ask our staff, or tap "Try again" in a moment.'],
        staffSteps = const ['Open Staff → Menu and enable items, or switch the active menu group.'],
        retryable = true,
        raw = null;

  /// G8: a legacy QR names a table the POS doesn't have.
  const AppError.tableNotFound()
      : kind = AppErrorKind.notFound,
        code = 'TBL-01',
        guestCause = "This QR code isn't linked to a table in our system.",
        staffCause = "The table on this QR code doesn't exist in the POS (renamed or deleted).",
        guestSteps = const ['Please ask our staff for a new QR code.'],
        staffSteps = const ['Check the table name in the POS matches the QR code.', 'Reprint the QR code.'],
        retryable = false,
        raw = null;

  /// G9: unknown route.
  const AppError.pageNotFound()
      : kind = AppErrorKind.notFound,
        code = '404',
        guestCause = "This link doesn't lead anywhere. It may be mistyped or out of date.",
        staffCause = "This link doesn't match any page in the app.",
        guestSteps = const ['Scan the QR code on your table to start ordering.'],
        staffSteps = const ['Go back to the home screen.'],
        retryable = false,
        raw = null;
}
