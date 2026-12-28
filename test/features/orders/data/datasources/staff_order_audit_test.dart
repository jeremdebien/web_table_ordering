import 'dart:convert';
import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient;
import 'package:web_table_ordering/features/orders/data/datasources/orders_local_datasource.dart';
import 'package:web_table_ordering/features/orders/data/order_source_provider.dart';
import 'package:web_table_ordering/features/table_qr/data/table_qr_session.dart';

/// Staff cancel / mark as paid go through the audited RPCs (consolidator 0104)
/// and fall back to the old calls only when the server lacks them.
void main() {
  late HttpServer server;
  late SupabaseClient client;
  late LocalOrdersDataSource ds;
  final calls = <(String, String, Map<String, dynamic>)>[]; // method, path?query, body

  /// Error code returned to the three-argument RPCs; null = success.
  String? auditedError;

  setUp(() async {
    HttpOverrides.global = null;
    dotenv.testLoad(fileInput: 'APP_MODE=local\nPOS_CLIENT_ID=web-1\nORDER_TYPE_CODE=1\n');
    SharedPreferences.setMockInitialValues({});
    calls.clear();
    auditedError = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final text = await utf8.decodeStream(req);
      final body = text.isEmpty ? <String, dynamic>{} : (jsonDecode(text) as Map).cast<String, dynamic>();
      calls.add((req.method, req.uri.toString(), body));
      final fail = auditedError != null && body.containsKey('p_staff_id');
      req.response.statusCode = fail ? (auditedError == 'PGRST202' ? 404 : 400) : 204;
      if (fail) {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'code': auditedError, 'message': 'nope', 'details': null, 'hint': null}));
      }
      await req.response.close();
    });
    client = SupabaseClient('http://127.0.0.1:${server.port}', 'key');
    ds = LocalOrdersDataSource(
      client,
      TableQrSession(await SharedPreferences.getInstance(), client),
      source: OrderSourceProvider(() => const OrderSource('kiosk', label: 'Kiosk 1')),
      staffId: () => 7,
    );
  });

  tearDown(() async {
    await client.dispose();
    await server.close(force: true);
  });

  const audited = {'p_sales_order_id': 42, 'p_staff_id': 7, 'p_client_id': 'web-1'};

  test('cancel and close send the staff and this web client, even on a kiosk', () async {
    await ds.cancelTableOrder(42);
    await ds.closeTableOrder(tableId: 3, salesOrderId: 42);
    expect(calls.map((c) => c.$2), ['/rest/v1/rpc/web_cancel_table_order', '/rest/v1/rpc/web_close_table_order']);
    expect(calls.map((c) => c.$3), everyElement(audited));
  });

  test('a server without 0104 gets the old calls', () async {
    auditedError = 'PGRST202';
    await ds.cancelTableOrder(42);
    expect(calls.last.$2, '/rest/v1/rpc/web_cancel_table_order');
    expect(calls.last.$3, {'p_sales_order_id': 42});

    await ds.closeTableOrder(tableId: 3, salesOrderId: 42);
    expect(calls.last.$1, 'PATCH');
    expect(calls.last.$2, contains('sales_order_id=eq.42'));
    expect(calls.last.$3, {'payment_status': 2});
  });

  test('any other error surfaces and never falls back', () async {
    auditedError = 'P0001';
    await expectLater(ds.cancelTableOrder(42), throwsException);
    await expectLater(ds.closeTableOrder(tableId: 3, salesOrderId: 42), throwsException);
    expect(calls, hasLength(2));
  });
}
