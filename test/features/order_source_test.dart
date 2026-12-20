// Who sent a web order round (consolidator 0101 placed_* columns) and that
// every bump and insert carries it, without changing the merge rule.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_table_ordering/core/config/app_variant.dart';
import 'package:web_table_ordering/features/orders/data/datasources/order_line_writes.dart';
import 'package:web_table_ordering/features/orders/data/models/sales_order_item_model.dart';
import 'package:web_table_ordering/features/orders/data/order_source_provider.dart';

SalesOrderItemModel _item(String b, int q, {String? device}) =>
    SalesOrderItemModel(itemBarcode: b, itemName: b, quantity: q, amount: 100, nickname: '', webDeviceId: device);

void main() {
  group('OrderSource.resolve', () {
    test('kiosk build: the kiosk name, even with a staff login', () {
      final s = OrderSource.resolve(variant: AppVariant.kiosk, kioskName: 'Kiosk 1', staffUserId: 9);
      expect(s.toColumns(), {'placed_source': 'kiosk', 'placed_label': 'Kiosk 1', 'placed_by': null});
    });

    test('kiosk without a name falls back to "Kiosk"', () {
      expect(OrderSource.resolve(variant: AppVariant.kiosk, kioskName: '  ').label, 'Kiosk');
    });

    test('staff logged in (waiter build or PIN login on the guest app): waiter + user id', () {
      for (final v in [AppVariant.waiter, AppVariant.web]) {
        expect(OrderSource.resolve(variant: v, staffUserId: 9).toColumns(),
            {'placed_source': 'waiter', 'placed_label': null, 'placed_by': 9});
      }
    });

    test('nobody logged in: guest QR order', () {
      expect(OrderSource.resolve(variant: AppVariant.web).source, 'qr');
      expect(OrderSource.resolve(variant: AppVariant.waiter).source, 'qr');
    });
  });

  test('kiosk name read from the kiosk settings storage', () async {
    SharedPreferences.setMockInitialValues({
      'kiosk_device_settings': jsonEncode({'deviceName': 'Front Kiosk', 'idleResetSeconds': 90}),
    });
    expect(OrderSourceProvider.kioskDeviceName(await SharedPreferences.getInstance()), 'Front Kiosk');
    SharedPreferences.setMockInitialValues({});
    expect(OrderSourceProvider.kioskDeviceName(await SharedPreferences.getInstance()), isNull);
  });

  test('bump and insert both carry the sender; merge rule unchanged', () {
    final placed = const OrderSource('kiosk', label: 'Kiosk 1').toColumns();
    final plan = planLineWrites(
      existingItems: [
        {'order_item_id': 11, 'item_barcode': 'A', 'quantity': 3, 'customer_name': '', 'web_device_id': 'dev-1'},
      ],
      items: [_item('A', 4, device: 'dev-1'), _item('A', 1, device: 'dev-2')],
      salesOrderId: 50,
      posClientId: 'pos-1',
      batchId: 'b',
      placed: placed,
    );
    expect(plan.updates.single.orderItemId, 11);
    expect(plan.updates.single.values['quantity'], 7.0);
    expect(plan.updates.single.values['placed_source'], 'kiosk');
    expect(plan.updates.single.values['placed_label'], 'Kiosk 1');
    expect(plan.newRows.single['web_device_id'], 'dev-2');
    expect(plan.newRows.single['placed_source'], 'kiosk');
  });

  test('no sender given: rows exactly as before', () {
    final plan = planLineWrites(
      existingItems: [],
      items: [_item('A', 1)],
      salesOrderId: 50,
      posClientId: 'pos-1',
      batchId: 'b',
    );
    expect(plan.newRows.single.keys.where((k) => k.startsWith('placed_')), isEmpty);
  });
}
