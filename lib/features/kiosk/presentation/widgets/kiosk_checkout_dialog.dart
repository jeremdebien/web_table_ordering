import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/di/injection_container.dart';
import '../../../../core/errors/app_error.dart';
import '../../../../core/widgets/error_panel.dart';
import '../../../orders/presentation/widgets/cart_summary.dart' show submitErrorFor;
import '../../../orders/presentation/bloc/cart_bloc.dart';
import '../../../table/data/datasources/table_data_source.dart';
import '../../data/kiosk_device_settings.dart';
import '../../data/kiosk_settings_repository.dart';

/// What the kiosk checkout placed, for the success screen.
class KioskOrderResult {
  final String tableName;
  final String customerName;
  const KioskOrderResult({required this.tableName, required this.customerName});
}

/// Asks for the table and customer name (each per the device settings: a
/// fixed table skips the table field; the name can be optional or off), then submits the cart to that table
/// (appending to its open order if it has one). Resolves to the result on
/// success, or null if cancelled.
Future<KioskOrderResult?> showKioskCheckoutDialog(BuildContext context) {
  return showDialog<KioskOrderResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => BlocProvider.value(
      value: context.read<CartBloc>(),
      child: const _KioskCheckoutDialog(),
    ),
  );
}

class _KioskCheckoutDialog extends StatefulWidget {
  const _KioskCheckoutDialog();

  @override
  State<_KioskCheckoutDialog> createState() => _KioskCheckoutDialogState();
}

class _KioskCheckoutDialogState extends State<_KioskCheckoutDialog> {
  static const _accent = Color.fromARGB(255, 235, 209, 16);

  final _formKey = GlobalKey<FormState>();
  final _tableController = TextEditingController();
  final _nameController = TextEditingController();
  final KioskDeviceSettings _device = sl<KioskSettingsRepository>().current;
  bool _submitting = false;
  AppError? _error;
  String _errorTitle = '';

  @override
  void dispose() {
    _tableController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting || !_formKey.currentState!.validate()) return;
    final tableInput = _device.fixedTableName ?? _tableController.text.trim();
    // Blank name (optional / off): fall back to the device name so the POS
    // line still says where it came from.
    final typedName = _device.customerName == CustomerNameMode.off ? '' : _nameController.text.trim();
    final customerName = typedName.isNotEmpty ? typedName : (_device.deviceName ?? 'Kiosk');
    setState(() {
      _submitting = true;
      _error = null;
    });

    final bloc = context.read<CartBloc>();
    try {
      // Resolve directly rather than via TableBloc, whose app-wide listeners
      // (e.g. staff HomePage) would react to a TableLoaded.
      final table = await sl<TableDataSource>().getTableByName(tableInput);

      final outcome = bloc.stream.firstWhere(
        (s) => s.status == CartStatus.submitted || s.status == CartStatus.failure,
      );
      bloc.add(SubmitOrder(
        tableId: table.tableId,
        guestCount: 1,
        customerName: customerName,
        reloadAfter: false,
      ));
      final state = await outcome;
      if (!mounted) return;

      if (state.status == CartStatus.submitted) {
        Navigator.of(context).pop(KioskOrderResult(
          tableName: table.description,
          customerName: typedName,
        ));
      } else {
        final error = submitErrorFor(state.errorMessage);
        setState(() {
          _submitting = false;
          _error = error;
          _errorTitle = switch (error.code) {
            'ORD-01' => 'Please ask our staff to add your order',
            'ORD-02' => 'Some items are no longer available',
            _ => "Your order wasn't sent",
          };
        });
      }
    } catch (e) {
      // getTableByName throws for an unknown table, but also when the POS
      // server can't be reached; only the first is the guest's typo.
      if (!mounted) return;
      final error = AppError.from(e);
      setState(() {
        _submitting = false;
        if (error.kind == AppErrorKind.notFound && _device.fixedTableName != null) {
          _errorTitle = "This kiosk's table \"$tableInput\" is missing";
          _error = const AppError(
            kind: AppErrorKind.server,
            code: 'TBL-03',
            guestCause: "This kiosk can't send orders right now.",
            staffCause: "The kiosk's fixed table no longer exists in the POS.",
            guestSteps: ['Please ask our staff for help.'],
            staffSteps: ['Open Device settings (tap the top-right corner 5 times) and pick an existing table.'],
            retryable: false,
          );
        } else if (error.kind == AppErrorKind.notFound) {
          _errorTitle = 'Table "$tableInput" not found';
          _error = const AppError(
            kind: AppErrorKind.notFound,
            code: 'TBL-02',
            guestCause: "We couldn't find a table with that name.",
            staffCause: "No table with that name exists in the POS.",
            guestSteps: ['Check the table name on your table stand, then try again.', 'Not sure? Please ask our staff.'],
            staffSteps: ['Check the table name in the POS.'],
            retryable: false,
          );
        } else {
          _errorTitle = "Couldn't reach the ordering system";
          _error = error;
        }
      });
    }
  }

  /// Guest-facing problems (typo, split, unavailable) talk to the customer;
  /// connection or server problems need staff, so they show staff steps.
  ErrorAudience get _errorAudience =>
      _error!.kind == AppErrorKind.domain || _error!.kind == AppErrorKind.notFound
          ? ErrorAudience.guest
          : ErrorAudience.staff;

  void _removeUnavailable() {
    final bloc = context.read<CartBloc>();
    final state = bloc.state;
    for (final line in state.items.where(state.isUnavailable).toList()) {
      bloc.add(RemoveFromCart(line));
    }
    // Nothing left to send: close so the guest can pick something else.
    final remaining = state.newOrders.where((l) => !state.isUnavailable(l));
    if (remaining.isEmpty) {
      Navigator.of(context).pop();
      return;
    }
    setState(() => _error = null);
  }

  InputDecoration _decoration(String label, String hint) {
    OutlineInputBorder border(Color color, [double width = 1]) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: color, width: width),
        );
    return InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: const TextStyle(color: _accent),
      hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.3)),
      filled: true,
      fillColor: Colors.white.withValues(alpha: 0.05),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      enabledBorder: border(Colors.white.withValues(alpha: 0.2)),
      focusedBorder: border(const Color(0xFFC5A880), 1.5),
      errorBorder: border(Colors.redAccent, 1.5),
      focusedErrorBorder: border(Colors.redAccent, 1.5),
    );
  }

  bool get _askName => _device.customerName != CustomerNameMode.off;

  String get _subtitle {
    final askTable = _device.fixedTableName == null;
    if (askTable && _askName) return 'Tell us your table and name so we can bring your order to you.';
    if (askTable) return 'Tell us your table so we can bring your order to you.';
    if (_askName) return 'Tell us your name so we can call you when your order is ready.';
    return 'Ready to send your order to the kitchen?';
  }

  String? _required(String? value, String message) =>
      (value == null || value.trim().isEmpty) ? message : null;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: const Color(0xFF121212),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.1), width: 1.5),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Place Your Order',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    fontFamily: 'PTSerif',
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _subtitle,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.7),
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 20),
                if (_device.fixedTableName == null) ...[
                TextFormField(
                  controller: _tableController,
                  enabled: !_submitting,
                  autofocus: true,
                  textCapitalization: TextCapitalization.characters,
                  textInputAction: TextInputAction.next,
                  style: const TextStyle(color: Colors.white, fontSize: 16),
                  decoration: _decoration('Table name', 'e.g. C6'),
                  validator: (v) => _required(v, 'Please enter your table name'),
                ),
                if (_askName) const SizedBox(height: 14),
                ],
                if (_askName)
                TextFormField(
                  controller: _nameController,
                  enabled: !_submitting,
                  autofocus: _device.fixedTableName != null,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.done,
                  onFieldSubmitted: (_) => _submit(),
                  style: const TextStyle(color: Colors.white, fontSize: 16),
                  decoration: _decoration(
                    _device.customerName == CustomerNameMode.optional ? 'Your name (optional)' : 'Your name',
                    'e.g. Joshua M.',
                  ),
                  validator: (v) => _device.customerName == CustomerNameMode.required
                      ? _required(v, 'Please enter your name')
                      : null,
                ),
                if (_error != null) ...[
                  const SizedBox(height: 14),
                  ErrorPanel(
                    layout: ErrorPanelLayout.compact,
                    dark: true,
                    audience: _errorAudience,
                    tone: _error!.code == 'ORD-01' ? ErrorTone.info : ErrorTone.error,
                    icon: switch (_error!.code) {
                      'ORD-01' => Icons.call_split_rounded,
                      'ORD-02' => Icons.remove_shopping_cart_outlined,
                      'TBL-02' || 'TBL-03' => Icons.table_restaurant_outlined,
                      _ => ErrorPanel.iconFor(_error!.kind),
                    },
                    title: _errorTitle,
                    error: _error!,
                    actionLabel: _error!.code == 'ORD-02' ? 'Remove unavailable items' : null,
                    actionIcon: Icons.delete_outline_rounded,
                    onAction: _error!.code == 'ORD-02' ? _removeUnavailable : null,
                  ),
                ],
                const SizedBox(height: 24),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: _submitting ? null : () => Navigator.of(context).pop(),
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white.withValues(alpha: 0.6),
                      ),
                      child: const Text('Cancel', style: TextStyle(fontWeight: FontWeight.bold)),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton(
                      onPressed: _submitting ? null : _submit,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _accent,
                        foregroundColor: Colors.black,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      child: _submitting
                          ? const SizedBox(
                              height: 18,
                              width: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
                            )
                          : const Text(
                              'Send Order',
                              style: TextStyle(fontWeight: FontWeight.bold, letterSpacing: 0.5),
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
  }
}
