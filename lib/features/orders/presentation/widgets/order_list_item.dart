import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/widgets/item_network_image.dart';
import '../../data/models/sales_order_item_model.dart';
import '../../data/models/line_customization.dart';
import '../bloc/cart_bloc.dart';
import 'serving_status_badge.dart';

/// Renders the stored special-instructions JSON as a compact human-readable
/// summary, e.g. "How done?: Rare • Notes: no salt". Returns null when empty.
String? formatSpecialInstructions(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List || decoded.isEmpty) return null;
    final parts = <String>[];
    for (final g in decoded) {
      final m = Map<String, dynamic>.from(g as Map);
      final label = (m['label'] as String?) ?? '';
      final choices = (m['choices'] as List?)?.map((e) => e.toString()).toList() ?? <String>[];
      final freeText = (m['free_text'] as String?)?.trim() ?? '';
      final answers = [...choices, if (freeText.isNotEmpty) freeText];
      if (answers.isEmpty) continue;
      parts.add(label.isEmpty ? answers.join(', ') : '$label: ${answers.join(', ')}');
    }
    return parts.isEmpty ? null : parts.join('  •  ');
  } catch (_) {
    return null;
  }
}

class OrderListItem extends StatelessWidget {
  final SalesOrderItemModel item;
  final String? displayImage;

  const OrderListItem({
    super.key,
    required this.item,
    this.displayImage,
  });

  @override
  Widget build(BuildContext context) {
    // Determine styling based on status
    final isCancelled = item.status == 'Cancelled';
    final textStyle = isCancelled
        ? const TextStyle(
            decoration: TextDecoration.lineThrough,
            color: Colors.grey,
          )
        : null;

    final priceStyle = isCancelled
        ? const TextStyle(
            fontWeight: FontWeight.bold,
            color: Colors.grey,
            decoration: TextDecoration.lineThrough,
          )
        : const TextStyle(fontWeight: FontWeight.bold);

    final quantityStyle = isCancelled
        ? const TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 14,
            decoration: TextDecoration.lineThrough, // Added line trough for consistency
            color: Colors.grey,
          )
        : const TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 14,
          );

    Widget buildImage() {
      if (displayImage != null && displayImage!.isNotEmpty) {
        return SizedBox(
          width: 40,
          height: 40,
          child: ItemNetworkImage(
            url: displayImage!,
            size: ItemImageSize.thumb,
            placeholder: Image.asset(
              'assets/images/logo.jpg',
              width: 40,
              height: 40,
              fit: BoxFit.cover,
            ),
          ),
        );
      }
      return Image.asset(
        'assets/images/logo.jpg',
        width: 40,
        height: 40,
        fit: BoxFit.cover,
      );
    }

    return ListTile(
      leading: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${item.quantity} x',
            style: quantityStyle,
          ),
          const SizedBox(width: 6),
          if (isCancelled)
            Opacity(
              opacity: 0.5,
              child: buildImage(),
            )
          else
            buildImage(),
        ],
      ),
      title: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Flexible(
            child: Text(
              item.itemName.isEmpty ? 'Unknown Item' : item.itemName,
              style: textStyle,
            ),
          ),
          // Kitchen serving state, advanced as staff scan each ticket barcode.
          // Hidden for lines not yet submitted and in online mode, where the
          // backing column doesn't exist.
          if (!isCancelled && item.hasServingStatus) ...[
            const SizedBox(width: 6),
            ServingStatusBadge(item: item),
          ],
        ],
      ),
      subtitle: Builder(
        builder: (context) {
          final instructions = formatSpecialInstructions(item.specialInstructions);
          final hasNote = item.note != null && item.note!.trim().isNotEmpty;
          final priceLine = isCancelled
              ? Text(
                  'Quantity: ${item.quantity}',
                  style: const TextStyle(color: Colors.grey),
                )
              : Text('₱${item.amount.toStringAsFixed(2)}');

          final customization = LineCustomization.displayLines(item.customization);
          if (instructions == null && !hasNote && customization.isEmpty) return priceLine;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              priceLine,
              for (final line in customization)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    line,
                    style: TextStyle(fontSize: 11, color: isCancelled ? Colors.grey : Colors.grey.shade800),
                  ),
                ),
              if (instructions != null)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    instructions,
                    style: TextStyle(
                      fontSize: 11,
                      color: isCancelled ? Colors.grey : Colors.grey.shade700,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ),
              if (hasNote)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.edit_note_rounded,
                        size: 14,
                        color: isCancelled ? Colors.grey : const Color(0xFFC5A880),
                      ),
                      const SizedBox(width: 3),
                      Expanded(
                        child: Text(
                          item.note!.trim(),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: isCancelled ? Colors.grey : const Color(0xFF8C6D46),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '₱${item.totalPrice.toStringAsFixed(2)}',
            style: priceStyle,
          ),
          if (item.originalQuantity == 0)
            IconButton(
              icon: const Icon(Icons.delete, color: Colors.red),
              onPressed: () {
                context.read<CartBloc>().add(
                  RemoveFromCart(item),
                );
              },
            ),
        ],
      ),
    );
  }
}
