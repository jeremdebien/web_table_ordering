// Baseline for the "placed by" feature: the rows a web submission writes to
// sales_order_item and its same-device merge rule must not change, except for
// the added placed_* keys. Golden generated before the feature.
// Regenerate on purpose: UPDATE_BASELINE=1 flutter test test/regression/placed_by_baseline_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:web_table_ordering/features/orders/data/datasources/order_line_writes.dart';
import 'package:web_table_ordering/features/orders/data/models/sales_order_item_model.dart';

final _update = Platform.environment['UPDATE_BASELINE'] == '1';

Map<String, dynamic> _stable(Map<String, dynamic> m) =>
    {for (final k in (m.keys.toList()..sort())) if (!k.startsWith('placed_')) k: m[k]};

SalesOrderItemModel _item(String b, int q, double unit, {String nick = '', String? device, String? note, String? custom}) =>
    SalesOrderItemModel(
      itemBarcode: b,
      itemName: b,
      quantity: q,
      amount: unit,
      nickname: nick,
      webDeviceId: device,
      note: note,
      customization: custom,
    );

void main() {
  test('line write plan unchanged (merge rule + row shapes)', () {
    final existing = [
      {'order_item_id': 11, 'item_barcode': 'A', 'quantity': 3, 'customer_name': '', 'web_device_id': 'dev-1'},
      {'order_item_id': 12, 'item_barcode': 'B', 'quantity': 1, 'customer_name': 'Ana', 'web_device_id': 'dev-2'},
    ];
    final plan = planLineWrites(
      existingItems: existing,
      items: [
        _item('A', 4, 100, device: 'dev-1'), // same device → bump 3 → 7
        _item('A', 2, 100, device: 'dev-9'), // other device → new line
        _item('B', 1, 50, nick: 'Ana', device: 'dev-2'), // bump
        _item('B', 1, 50, nick: 'Ben', device: 'dev-2'), // other name → new
        _item('A', 1, 100, device: 'dev-1', note: 'no salt'), // note → new
        _item('A', 1, 100, device: 'dev-1'), // stacks again on 11 → 8
      ],
      salesOrderId: 50,
      posClientId: 'pos-1',
      batchId: 'batch-1',
      qrToken: 'tok',
    );
    final actual = const JsonEncoder.withIndent('  ').convert({
      'updates': [for (final u in plan.updates) {'id': u.orderItemId, ..._stable(u.values)}],
      'newRows': [for (final r in plan.newRows) _stable(r)],
    });
    final f = File('test/regression/goldens/web_line_writes.json');
    if (_update) {
      f.createSync(recursive: true);
      f.writeAsStringSync(actual);
      return;
    }
    expect(actual, f.readAsStringSync().replaceAll('\r\n', '\n'));
  });
}
