import 'dart:convert';

import '../models/line_customization.dart';
import '../models/sales_order_item_model.dart';

/// One quantity bump on an existing sales_order_item row.
class LineUpdate {
  final Object orderItemId;
  final Map<String, dynamic> values;
  const LineUpdate(this.orderItemId, this.values);
}

/// What one web submission writes to sales_order_item: bumps for lines that
/// merge into an existing line, inserts for the rest. Pure, so the merge rule
/// and row shapes can be tested without Supabase.
class LineWritePlan {
  final List<LineUpdate> updates;
  final List<Map<String, dynamic>> newRows;
  const LineWritePlan(this.updates, this.newRows);
}

/// [placed] is the sender's sales_order_item columns (OrderSource.toColumns),
/// added to every bump and insert; empty leaves them out.
///
/// Mutates [existingItems] quantities as it goes, so several cart lines of the
/// same item in one batch stack correctly (same as before the extraction).
LineWritePlan planLineWrites({
  required List<Map<String, dynamic>> existingItems,
  required List<SalesOrderItemModel> items,
  required int salesOrderId,
  required String posClientId,
  required String batchId,
  String? qrToken,
  Map<String, dynamic> placed = const {},
}) {
  final updates = <LineUpdate>[];
  final newRows = <Map<String, dynamic>>[];

  for (final item in items) {
    // Merge only into a line from the SAME device — different devices keep
    // separate lines even with the same item/nickname/instructions.
    final matchIndex = existingItems.indexWhere((existing) =>
        existing['item_barcode'] == item.itemBarcode &&
        (existing['customer_name'] ?? '') == item.nickname &&
        (existing['web_device_id'] as String?) == item.webDeviceId &&
        normalizeLineInstructions(existing['special_instructions'] as String?) ==
            normalizeLineInstructions(item.specialInstructions) &&
        ((existing['note'] as String?)?.trim() ?? '') == (item.note?.trim() ?? '') &&
        LineCustomization.fingerprint(existing['customization'] as String?) ==
            LineCustomization.fingerprint(item.customization));

    if (matchIndex > -1) {
      final validMatch = existingItems[matchIndex];
      final oldQty = (validMatch['quantity'] as num).toDouble();
      final newQty = oldQty + item.quantity;
      final newAmount = newQty * item.amount;

      updates.add(LineUpdate(validMatch['order_item_id'] as Object, {
        'quantity': newQty,
        'amount': newAmount,
        // Re-stamp so the newly-ordered delta routes to THIS send's
        // kitchen card rather than the original submission's.
        'kds_batch_id': batchId,
        'qr_token': ?qrToken,
        // Who sent this round (0101), for the kitchen slip's Placed By line.
        ...placed,
      }));

      // Update local list in case of multiple items of same barcode in one batch
      existingItems[matchIndex]['quantity'] = newQty;
    } else {
      newRows.add({
        'pos_client_id': posClientId,
        'sales_order_id': salesOrderId,
        'item_barcode': item.itemBarcode,
        'quantity': item.quantity,
        'amount': item.amount * item.quantity,
        'item_modifiers': item.itemModifiers,
        'is_disc_exempt': item.isDiscExempt,
        'item_discount': item.itemDiscount,
        'customer_name': item.nickname,
        'web_device_id': item.webDeviceId,
        'special_instructions': item.specialInstructions,
        'note': item.note,
        // POS product customization (consolidator 0082/0083); the KDS
        // ingest + print_job triggers forward it to kitchen tickets.
        'customization': ?item.customization,
        'base_variant_barcode': ?item.baseVariantBarcode,
        'kds_batch_id': batchId,
        'qr_token': ?qrToken,
        ...placed,
      });
    }
  }
  return LineWritePlan(updates, newRows);
}

/// Canonical string form of a special-instructions JSON payload so two order
/// lines are treated as "same instructions" only when their answers match
/// (groups sorted by id, choices sorted). Null/empty both normalize to ''.
String normalizeLineInstructions(String? raw) {
  if (raw == null || raw.trim().isEmpty) return '';
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return raw;
    final groups = decoded.map((g) {
      final m = Map<String, dynamic>.from(g as Map);
      final choices = (m['choices'] as List?)?.map((e) => e.toString()).toList() ?? <String>[];
      choices.sort();
      return {
        'group_id': m['group_id'],
        'choices': choices,
        'free_text': (m['free_text'] as String?)?.trim() ?? '',
      };
    }).toList()
      ..sort((a, b) => '${a['group_id']}'.compareTo('${b['group_id']}'));
    return jsonEncode(groups);
  } catch (_) {
    return raw;
  }
}
