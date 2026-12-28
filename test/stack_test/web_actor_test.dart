// Web table ordering actor for the stack test (kwikpos_lite tool/stack_test).
// Places QR orders through the app's real LocalOrdersDataSource against the
// LOCAL sandbox consolidator. Skipped unless the orchestrator passes STACK_URL.
//
//   flutter test test/stack_test/web_actor_test.dart \
//     --dart-define=STACK_URL=http://127.0.0.1:55621 --dart-define=STACK_KEY=<anon key> \
//     --dart-define=STEP_FILE=<steps.json> --dart-define=STATE_FILE=<state.json>
//
// Steps (JSON list):
//   {"op":"order", "table":2, "guests":2, "source":"qr",
//    "lines":[{"barcode":"10121","qty":1,"amount":610,"note":"No onions","name":"Guest A"}]}
//   {"op":"summary", "table":2}     // enqueue_order_summary for the table's open order
//   {"op":"cancel", "table":2, "staff":1}  // staff cancels the table's open order
//   {"op":"close", "table":2, "staff":1}   // staff marks it as paid
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient;
import 'package:web_table_ordering/features/orders/data/datasources/orders_local_datasource.dart';
import 'package:web_table_ordering/features/orders/data/models/sales_order_item_model.dart';
import 'package:web_table_ordering/features/orders/data/order_source_provider.dart';
import 'package:web_table_ordering/features/table_qr/data/table_qr_session.dart';

const _url = String.fromEnvironment('STACK_URL');
const _key = String.fromEnvironment('STACK_KEY');
const _stepFile = String.fromEnvironment('STEP_FILE');

/// The web app's pos_clients row in the stack seed.
const _webClientId = 'stack-web';

void main() {
  final enabled = _url.isNotEmpty;

  test('Web actor', () async {
    final uri = Uri.parse(_url);
    if (uri.host != '127.0.0.1' && uri.host != 'localhost') {
      fail('Refusing: STACK_URL must be the local sandbox, got ${uri.host}');
    }
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;

    // AppConfig reads these; local mode writes sales_order_2 / sales_order_item.
    dotenv.testLoad(fileInput: 'APP_MODE=local\nPOS_CLIENT_ID=$_webClientId\nORDER_TYPE_CODE=1\n');
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    final sb = SupabaseClient(_url, _key);
    final steps = (jsonDecode(File(_stepFile).readAsStringSync()) as List).cast<Map<String, dynamic>>();

    for (final step in steps) {
      final op = step['op'] as String;
      stdout.writeln('[web] $op ${jsonEncode(step)}');
      switch (op) {
        case 'order':
          final source = (step['source'] as String?) ?? 'qr';
          final ds = LocalOrdersDataSource(sb, TableQrSession(prefs, sb),
              source: OrderSourceProvider(() => OrderSource(source, label: step['label'] as String?, userId: step['staff'] as int?)));
          await ds.submitSalesOrder(
            tableId: step['table'] as int,
            guestCount: (step['guests'] as int?) ?? 1,
            items: [
              for (final l in (step['lines'] as List).cast<Map<String, dynamic>>())
                SalesOrderItemModel(
                  itemBarcode: l['barcode'] as String,
                  quantity: l['qty'] as int,
                  amount: (l['amount'] as num).toDouble(),
                  note: l['note'] as String?,
                  nickname: (l['name'] as String?) ?? '',
                  webDeviceId: 'stack-web-device',
                ),
            ],
          );

        case 'summary':
          final row = await sb
              .from('sales_order_2')
              .select('sales_order_id')
              .eq('table_id', step['table'] as int)
              .eq('payment_status', 0)
              .single();
          await sb.rpc('enqueue_order_summary', params: {'p_sales_order_id': row['sales_order_id']});

        case 'cancel':
        case 'close':
          final table = step['table'] as int;
          final row = await sb
              .from('sales_order_2')
              .select('sales_order_id')
              .eq('table_id', table)
              .eq('payment_status', 0)
              .single();
          final id = row['sales_order_id'] as int;
          final ds = LocalOrdersDataSource(sb, TableQrSession(prefs, sb), staffId: () => step['staff'] as int?);
          await (op == 'cancel' ? ds.cancelTableOrder(id) : ds.closeTableOrder(tableId: table, salesOrderId: id));

        default:
          fail('unknown web step op: $op');
      }
    }
  }, skip: enabled ? false : 'stack test: run via kwikpos_lite tool/stack_test/run.ps1', timeout: const Timeout(Duration(minutes: 3)));
}
