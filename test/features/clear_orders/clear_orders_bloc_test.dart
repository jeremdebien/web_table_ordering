import 'package:flutter_test/flutter_test.dart';
import 'package:web_table_ordering/features/clear_orders/presentation/bloc/clear_orders_bloc.dart';
import 'package:web_table_ordering/features/orders/data/datasources/orders_data_source.dart';
import 'package:web_table_ordering/features/orders/data/models/sales_order_model.dart';
import 'package:web_table_ordering/features/table/data/datasources/table_data_source.dart';
import 'package:web_table_ordering/features/table/data/models/ground_model.dart';
import 'package:web_table_ordering/features/table/data/models/layout_item_model.dart';
import 'package:web_table_ordering/features/table/data/models/table_model.dart';

class _Orders implements OrdersDataSource {
  final calls = <String>[];
  bool kdsFails = false;

  @override
  Future<List<SalesOrderModel>> getOpenOrders() async => [];
  @override
  Future<void> closeTableOrder({required int tableId, required int salesOrderId}) async =>
      calls.add('close $tableId/$salesOrderId');
  @override
  Future<void> completeKdsForSalesOrder(int salesOrderId) async {
    calls.add('kds $salesOrderId');
    if (kdsFails) throw Exception('kds');
  }

  @override
  Future<void> updatePaymentStatus({required int tableId, required int status, int? salesOrderId}) async =>
      calls.add('status $tableId=$status');
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Tables implements TableDataSource {
  @override
  Future<List<GroundModel>> getGrounds() async => [];
  @override
  Future<List<TableModel>> getTables() async => [];
  @override
  Future<List<LayoutItemModel>> getLayoutItems() async => [];
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  Future<(List<String>, ClearOrdersLoaded)> clear(ClearTable event, {bool kdsFails = false}) async {
    final orders = _Orders()..kdsFails = kdsFails;
    final bloc = ClearOrdersBloc(_Tables(), orders)..add(const LoadTables());
    await bloc.stream.firstWhere((s) => s is ClearOrdersLoaded);
    bloc.add(event);
    final done = await bloc.stream.firstWhere((s) => s is ClearOrdersLoaded && !s.isClearing);
    await bloc.close();
    return (orders.calls, done as ClearOrdersLoaded);
  }

  test('mark as paid uses the audited close; a KDS failure does not block it', () async {
    final (calls, state) = await clear(const ClearTable(tableId: 3, salesOrderId: 42), kdsFails: true);
    expect(calls, ['close 3/42', 'kds 42']);
    expect(state.clearError, isNull);
  });

  test('without an order id it still closes by table', () async {
    final (calls, _) = await clear(const ClearTable(tableId: 3));
    expect(calls, ['status 3=2']);
  });
}
