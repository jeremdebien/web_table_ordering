import 'package:flutter/material.dart';

import '../../../../core/widgets/item_network_image.dart';

class MenuItemCard extends StatelessWidget {
  final dynamic item;
  final VoidCallback onTap;
  // Staff logged in and this is a staff-only item.
  final bool showStaffBadge;
  // POS sold out / outside its schedule ('Sold out', 'Not available now'): the
  // card is dimmed, badged and can't be tapped, like the POS grid.
  final String? unavailableReason;
  // Kiosk device display options; the slots stay so card heights don't change.
  final bool hidePrice;
  final bool hideDetails;

  const MenuItemCard({
    super.key,
    required this.item,
    required this.onTap,
    this.showStaffBadge = false,
    this.unavailableReason,
    this.hidePrice = false,
    this.hideDetails = false,
  });

  @override
  Widget build(BuildContext context) {
    final unavailable = unavailableReason != null;
    return GestureDetector(
      onTap: unavailable ? null : onTap,
      child: Opacity(
        opacity: unavailable ? 0.45 : 1,
        child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.grey.shade100),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.06),
              blurRadius: 16,
              spreadRadius: 0,
              offset: const Offset(0, 6),
            ),
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 6,
              spreadRadius: -2,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Square image, uniform across every card.
            ClipRRect(
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(20),
              ),
              child: AspectRatio(
                aspectRatio: 1,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    item.displayImage != null
                        ? ItemNetworkImage(
                            url: item.displayImage!,
                            size: ItemImageSize.card,
                            placeholder: const _Placeholder(),
                          )
                        : const _Placeholder(),
                    if (showStaffBadge)
                      const Positioned(top: 8, left: 8, child: StaffBadge()),
                    if (unavailable)
                      Center(child: UnavailableBadge(label: unavailableReason!)),
                  ],
                ),
              ),
            ),
            // Details
            Padding(
              padding: const EdgeInsets.all(12.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Fixed 2-line slot with the name vertically centered. The
                  // constant height keeps the square image uniform and the price
                  // row aligned across cards; the font never shrinks.
                  SizedBox(
                    height: 38,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        item.name,
                        style: const TextStyle(
                          fontSize: 14,
                          height: 1.3,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF1A1A1A),
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  // Fixed 1-line slot for POS item_details; kept even when empty
                  // so cards stay the same height and price rows align.
                  SizedBox(
                    height: 18,
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: hideDetails || item.details == null
                          ? null
                          : Text(
                              item.details!,
                              style: TextStyle(
                                fontSize: 11.5,
                                height: 1.3,
                                color: Colors.grey.shade600,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        hidePrice ? '' : '₱${item.price.toStringAsFixed(0)}',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF1A1A1A),
                        ),
                      ),
                      if (!unavailable)
                        Container(
                          padding: const EdgeInsets.all(6),
                          decoration: const BoxDecoration(
                            color: Color(0xFF1A1A1A),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.add,
                            color: Colors.white,
                            size: 18,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }
}

/// Dark pill over an unavailable item's image ("SOLD OUT", "NOT AVAILABLE NOW").
class UnavailableBadge extends StatelessWidget {
  final String label;

  const UnavailableBadge({super.key, required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        label.toUpperCase(),
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w800,
          color: Colors.white,
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}

/// Amber "STAFF" pill marking staff-only items (shown to logged-in staff only).
class StaffBadge extends StatelessWidget {
  const StaffBadge({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.amber,
        borderRadius: BorderRadius.circular(10),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.2), blurRadius: 4)],
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.badge, size: 12, color: Colors.black),
          SizedBox(width: 3),
          Text('STAFF', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: Colors.black)),
        ],
      ),
    );
  }
}

class _Placeholder extends StatelessWidget {
  const _Placeholder();

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.grey.shade100,
      child: const Icon(Icons.restaurant, size: 50, color: Colors.grey),
    );
  }
}
