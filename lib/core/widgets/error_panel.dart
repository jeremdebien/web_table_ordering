import 'package:flutter/material.dart';

import '../config/brand_config.dart';
import '../errors/app_error.dart';

/// Where the panel sits, which sets its size and chrome.
enum ErrorPanelLayout {
  /// Whole page over the store background (table home, 404, QR pages).
  fullScreen,

  /// Inside a page body (menu, floor plan, curation). Not scrollable itself;
  /// wrap it in a Center / scroll view as the page needs.
  inline,

  /// Translucent dark card for pages that already paint the store background
  /// (table home). Not scrollable itself.
  card,

  /// Inside a sheet or dialog (cart, kiosk checkout). Steps start collapsed.
  compact,
}

/// Error (red) or information (gold) styling. A requested bill or an empty menu
/// isn't a failure, so it uses [info].
enum ErrorTone { error, info }

/// One layout for every error in the app: icon, title, probable cause,
/// numbered troubleshooting steps, an action button, and the error code. Raw
/// error text appears only for staff, under "Details".
class ErrorPanel extends StatefulWidget {
  final String title;
  final AppError error;

  /// Defaults to an icon for the error's kind ([iconFor]).
  final IconData? icon;
  final ErrorPanelLayout layout;
  final ErrorTone tone;

  /// Dark surface (waiter screens, full-screen pages). Ignored for
  /// [ErrorPanelLayout.fullScreen], which is always dark.
  final bool dark;

  /// Shown as "Try again" when the error is retryable (unless [forceRetry]).
  final VoidCallback? onRetry;

  /// Show [onRetry] even when [AppError.retryable] is false.
  final bool forceRetry;

  /// A different main action (e.g. "Remove unavailable items", "Back to home").
  final String? actionLabel;
  final IconData? actionIcon;
  final VoidCallback? onAction;

  /// Store logo above the icon (full-screen pages).
  final bool showLogo;

  final ErrorAudience? audience;

  const ErrorPanel({
    super.key,
    required this.title,
    required this.error,
    this.icon,
    this.layout = ErrorPanelLayout.inline,
    this.tone = ErrorTone.error,
    this.dark = false,
    this.onRetry,
    this.forceRetry = false,
    this.actionLabel,
    this.actionIcon,
    this.onAction,
    this.showLogo = false,
    this.audience,
  });

  /// Icon matching the probable cause: Wi-Fi off only for connection
  /// problems, so a server error doesn't send people to check their Wi-Fi.
  static IconData iconFor(AppErrorKind kind) => switch (kind) {
        AppErrorKind.network || AppErrorKind.timeout => Icons.wifi_off_rounded,
        AppErrorKind.server => Icons.dns_rounded,
        AppErrorKind.notFound => Icons.search_off_rounded,
        AppErrorKind.forbidden => Icons.lock_outline_rounded,
        AppErrorKind.domain => Icons.info_outline_rounded,
        AppErrorKind.unknown => Icons.error_outline_rounded,
      };

  @override
  State<ErrorPanel> createState() => _ErrorPanelState();
}

class _ErrorPanelState extends State<ErrorPanel> {
  static const _gold = Color(0xFFC5A880);
  static const _red = Color(0xFFE5484D);

  late bool _stepsOpen = widget.layout != ErrorPanelLayout.compact;
  bool _detailsOpen = false;

  bool get _dark =>
      widget.layout == ErrorPanelLayout.fullScreen || widget.layout == ErrorPanelLayout.card || widget.dark;
  Color get _fg => _dark ? Colors.white : const Color(0xFF1A1A1A);
  Color get _muted => _dark ? Colors.white70 : Colors.black54;
  Color get _faint => _dark ? Colors.white38 : Colors.black38;
  Color get _accent => widget.tone == ErrorTone.info ? _gold : _red;
  ErrorAudience get _audience => widget.audience ?? AppError.defaultAudience;
  IconData get _icon => widget.icon ?? ErrorPanel.iconFor(widget.error.kind);

  @override
  Widget build(BuildContext context) {
    final content = _content();
    final card = Container(
      constraints: const BoxConstraints(maxWidth: 420),
      margin: const EdgeInsets.symmetric(horizontal: 24),
      padding: const EdgeInsets.fromLTRB(24, 28, 24, 20),
      // Solid card: a see-through one let the store photo show behind the
      // text and made it hard to read.
      decoration: BoxDecoration(
        color: const Color(0xFF161616),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Colors.white24),
        boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 24, offset: Offset(0, 8))],
      ),
      child: content,
    );
    switch (widget.layout) {
      case ErrorPanelLayout.fullScreen:
        final brand = BrandConfig.current;
        return Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                image: DecorationImage(image: brand.backgroundImage, fit: BoxFit.cover),
              ),
            ),
            Container(color: Colors.black.withValues(alpha: 0.55)),
            SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: card,
                ),
              ),
            ),
          ],
        );
      case ErrorPanelLayout.card:
        return card;
      case ErrorPanelLayout.inline:
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420), child: content),
        );
      case ErrorPanelLayout.compact:
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            // Opaque on dark surfaces: the PIN login sits on the store photo,
            // which would show through a translucent tint.
            color: _dark
                ? Color.alphaBlend(_accent.withValues(alpha: 0.14), const Color(0xFF161616))
                : _accent.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _accent.withValues(alpha: 0.45)),
          ),
          child: content,
        );
    }
  }

  Widget _content() {
    final compact = widget.layout == ErrorPanelLayout.compact;
    final steps = widget.error.steps(_audience);
    final showRetry = widget.onRetry != null && (widget.error.retryable || widget.forceRetry);
    final align = compact ? CrossAxisAlignment.start : CrossAxisAlignment.center;
    final textAlign = compact ? TextAlign.start : TextAlign.center;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: align,
      children: [
        if (widget.showLogo) ...[
          ClipOval(
            child: Image.asset(BrandConfig.current.logoAsset, width: 88, height: 88, fit: BoxFit.cover),
          ),
          const SizedBox(height: 20),
        ],
        if (compact)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(_icon, color: _accent, size: 22),
              const SizedBox(width: 10),
              Expanded(child: _titleText(17, textAlign)),
            ],
          )
        else ...[
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _accent.withValues(alpha: 0.15),
              border: Border.all(color: _accent.withValues(alpha: 0.5), width: 1.5),
            ),
            child: Icon(_icon, color: _accent, size: 36),
          ),
          const SizedBox(height: 18),
          _titleText(21, textAlign),
        ],
        const SizedBox(height: 8),
        Padding(
          padding: EdgeInsets.only(left: compact ? 32 : 0),
          child: Text(
            widget.error.cause(_audience),
            textAlign: textAlign,
            style: TextStyle(color: _muted, fontSize: compact ? 14 : 15, height: 1.45),
          ),
        ),
        if (steps.isNotEmpty) ...[
          SizedBox(height: compact ? 8 : 18),
          _steps(steps, compact),
        ],
        if (showRetry || widget.onAction != null) ...[
          SizedBox(height: compact ? 12 : 20),
          _buttons(showRetry, compact),
        ],
        SizedBox(height: compact ? 8 : 16),
        _footer(compact),
      ],
    );
  }

  Widget _titleText(double size, TextAlign align) => Text(
        widget.title,
        textAlign: align,
        style: TextStyle(color: _fg, fontSize: size, fontWeight: FontWeight.bold, height: 1.25),
      );

  Widget _steps(List<String> steps, bool compact) {
    final header = InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => setState(() => _stepsOpen = !_stepsOpen),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lightbulb_outline_rounded, size: 16, color: _gold),
            const SizedBox(width: 6),
            Text(
              'What can I try?',
              style: TextStyle(color: _fg, fontSize: 14, fontWeight: FontWeight.w600),
            ),
            Icon(_stepsOpen ? Icons.expand_less : Icons.expand_more, size: 18, color: _muted),
          ],
        ),
      ),
    );

    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(compact ? 32 : 14, compact ? 0 : 10, compact ? 0 : 14, compact ? 0 : 10),
      decoration: compact
          ? null
          : BoxDecoration(
              color: (_dark ? Colors.white : Colors.black).withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(14),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          header,
          if (_stepsOpen)
            for (var i = 0; i < steps.length; i++)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 20,
                      height: 20,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(shape: BoxShape.circle, color: _gold.withValues(alpha: 0.2)),
                      child: Text(
                        '${i + 1}',
                        style: TextStyle(color: _fg, fontSize: 11, fontWeight: FontWeight.bold),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(steps[i], style: TextStyle(color: _muted, fontSize: 13.5, height: 1.4)),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }

  Widget _buttons(bool showRetry, bool compact) {
    final buttons = <Widget>[
      if (widget.onAction != null)
        _button(
          label: widget.actionLabel ?? 'OK',
          icon: widget.actionIcon,
          onPressed: widget.onAction!,
          primary: true,
        ),
      if (showRetry)
        _button(
          label: 'Try again',
          icon: Icons.refresh_rounded,
          onPressed: widget.onRetry!,
          primary: widget.onAction == null,
        ),
    ];
    if (compact) {
      return Padding(
        padding: const EdgeInsets.only(left: 32),
        child: Wrap(spacing: 8, runSpacing: 8, children: buttons),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < buttons.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          buttons[i],
        ],
      ],
    );
  }

  Widget _button({
    required String label,
    IconData? icon,
    required VoidCallback onPressed,
    required bool primary,
  }) {
    final compact = widget.layout == ErrorPanelLayout.compact;
    final bg = primary ? (_dark ? Colors.white : const Color(0xFF1A1A1A)) : Colors.transparent;
    final fg = primary ? (_dark ? Colors.black : Colors.white) : _fg;
    final style = ElevatedButton.styleFrom(
      backgroundColor: bg,
      foregroundColor: fg,
      elevation: 0,
      padding: EdgeInsets.symmetric(horizontal: 18, vertical: compact ? 10 : 14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: primary ? BorderSide.none : BorderSide(color: _faint),
      ),
      textStyle: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
    );
    return icon == null
        ? ElevatedButton(style: style, onPressed: onPressed, child: Text(label))
        : ElevatedButton.icon(style: style, onPressed: onPressed, icon: Icon(icon, size: 18), label: Text(label));
  }

  Widget _footer(bool compact) {
    final staff = _audience == ErrorAudience.staff;
    final raw = widget.error.raw;
    final codeText = Text(
      'Error code: ${widget.error.code}',
      style: TextStyle(color: _faint, fontSize: 11.5, letterSpacing: 0.3),
    );
    if (!staff || raw == null || raw.isEmpty) {
      return Padding(padding: EdgeInsets.only(left: compact ? 32 : 0), child: codeText);
    }
    return Padding(
      padding: EdgeInsets.only(left: compact ? 32 : 0),
      child: Column(
        crossAxisAlignment: compact ? CrossAxisAlignment.start : CrossAxisAlignment.center,
        children: [
          InkWell(
            onTap: () => setState(() => _detailsOpen = !_detailsOpen),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                codeText,
                const SizedBox(width: 6),
                Text('· Details', style: TextStyle(color: _muted, fontSize: 11.5, fontWeight: FontWeight.w600)),
                Icon(_detailsOpen ? Icons.expand_less : Icons.expand_more, size: 16, color: _muted),
              ],
            ),
          ),
          if (_detailsOpen) ...[
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: (_dark ? Colors.white : Colors.black).withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(
                raw,
                style: TextStyle(color: _muted, fontSize: 11.5, fontFamily: 'monospace', height: 1.35),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
