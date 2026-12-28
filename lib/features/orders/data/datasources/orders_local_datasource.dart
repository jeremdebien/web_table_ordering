import 'package:get_it/get_it.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:rxdart/rxdart.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/config/app_config.dart';
import '../../../auth/data/auth_session_store.dart';
import '../../../table_qr/data/table_qr_session.dart';
import '../models/sales_order_model.dart';
import '../models/sales_order_item_model.dart';
import 'orders_data_source.dart';
import 'order_line_writes.dart';
import '../order_source_provider.dart';

/// Local (self-hosted) orders backend targeting the local_supabase_migration
/// schema: header `sales_order_2`, lines `sales_order_item`, ownership stamped
/// with `pos_client_id`. There is no pending stage — lines are written directly
/// to `sales_order_item` and always read back as "Accepted".
class LocalOrdersDataSource implements OrdersDataSource {
  final SupabaseClient _client;
  final TableQrSession _qrSession;
  final OrderSourceProvider _source;

  /// The logged-in staff user, for the Audit Trail. Not [OrderSource.userId]:
  /// that is null on a kiosk even with staff logged in.
  final int? Function() _staffId;

  LocalOrdersDataSource(this._client, this._qrSession, {OrderSourceProvider? source, int? Function()? staffId})
      : _source = source ?? OrderSourceProvider.fromDevice(),
        _staffId = staffId ?? _sessionStaffId;

  static int? _sessionStaffId() {
    try {
      return GetIt.instance<AuthSessionStore>().read()?.id;
    } catch (_) {
      return null;
    }
  }

  /// Runs a staff action through its audited RPC (consolidator migration 0104).
  /// Only when the server does not have that function, runs [legacy] instead;
  /// every other failure surfaces.
  Future<void> _auditedStaffRpc(String function, int salesOrderId, Future<void> Function() legacy) async {
    try {
      await _client.rpc(function, params: {
        'p_sales_order_id': salesOrderId,
        'p_staff_id': _staffId(),
        'p_client_id': _posClientId,
      });
    } on PostgrestException catch (e) {
      if (e.code != 'PGRST202') rethrow;
      await legacy();
    }
  }

  /// True once the consolidator rejected the placed_* columns (0101 not
  /// applied): later sends leave them out until the app reloads.
  static bool _placedColumnsMissing = false;

  static bool _isMissingPlacedColumn(Object e) {
    final s = e.toString();
    return s.contains('placed_') && (s.contains('PGRST204') || s.contains('42703') || s.contains('column'));
  }

  static Map<String, dynamic> _withoutPlaced(Map<String, dynamic> row) =>
      {for (final e in row.entries) if (!e.key.startsWith('placed_')) e.key: e.value};

  /// Runs [write] with the placed_* columns; if the server lacks them, once
  /// more without (the failed call saved nothing).
  Future<void> _writeWithPlaced(Future<void> Function(bool withPlaced) write) async {
    if (_placedColumnsMissing) return write(false);
    try {
      await write(true);
    } catch (e) {
      if (!_isMissingPlacedColumn(e)) rethrow;
      _placedColumnsMissing = true;
      await write(false);
    }
  }

  String get _posClientId => AppConfig.posClientId;
  int get _orderType => AppConfig.orderTypeCode;

  /// Find the active header id for a table, or null when the table has no open
  /// order yet.
  ///
  /// Throws [SplitTableException] when the table has been split on the POS into
  /// multiple bills (any open row flagged `is_split_bill = 1`, or simply more
  /// than one open header). The web app has no UI to choose which bill new items
  /// join, and the old `.maybeSingle()` read would have thrown a raw error on the
  /// multi-row result — so we surface a guest-friendly message instead.
  Future<int?> _activeSalesOrderId(int tableId) async {
    final rows = await _client
        .from('sales_order_2')
        .select('sales_order_id, is_split_bill')
        .eq('table_id', tableId)
        .or('payment_status.eq.0,payment_status.eq.1');

    final open = List<Map<String, dynamic>>.from(rows);
    if (open.isEmpty) return null;

    final hasSplit = open.any((r) => ((r['is_split_bill'] as num?)?.toInt() ?? 0) == 1);
    if (hasSplit || open.length > 1) {
      throw const SplitTableException();
    }
    return (open.first['sales_order_id'] as num).toInt();
  }

  /// Submit items directly to the sales order (reuse open header or create one).
  @override
  Future<void> submitSalesOrder({
    required int tableId,
    required int guestCount,
    required List<SalesOrderItemModel> items,
  }) async {
    // Dynamic table QR token (null in static mode / no scan); the consolidator
    // only checks it when the store runs dynamic mode (migration 0061).
    final qrToken = _qrSession.tokenForTable(tableId);
    try {
      // 1. Reuse the open header for this table, or insert a new one.
      int? salesOrderId = await _activeSalesOrderId(tableId);

      if (salesOrderId == null) {
        try {
          final inserted = await _client
              .from('sales_order_2')
              .insert({
                'pos_client_id': _posClientId,
                'table_id': tableId,
                'guest_count': guestCount,
                'order_type': _orderType,
                'payment_status': 0,
                'qr_token': ?qrToken,
              })
              .select('sales_order_id')
              .single();
          salesOrderId = (inserted['sales_order_id'] as num).toInt();
        } on PostgrestException catch (e) {
          // Unique-violation on uq_sales_order_2_open_table: another device won
          // the race and created the open header first. Re-read it and merge our
          // items into that header instead of creating a duplicate.
          if (e.code == '23505') {
            salesOrderId = await _activeSalesOrderId(tableId);
          }
          if (salesOrderId == null) rethrow;
        }
      }

      // 2. Process and insert/update lines in sales_order_item (no pending stage).
      if (items.isNotEmpty) {
        // One batch id per submission: every line touched by this send shares it
        // so the KDS ingest trigger groups them into a single kitchen card (a
        // later send to the same order becomes a new card). See migration 0028.
        final batchId = const Uuid().v4();

        // Fetch existing items for this order to check for duplicates
        final existingItemsRes = await _client
            .from('sales_order_item')
            .select('order_item_id, item_barcode, quantity, customer_name, web_device_id, special_instructions, note, customization')
            .eq('sales_order_id', salesOrderId);

        final existingItems = List<Map<String, dynamic>>.from(existingItemsRes);

        final plan = planLineWrites(
          existingItems: existingItems,
          items: items,
          salesOrderId: salesOrderId,
          posClientId: _posClientId,
          batchId: batchId,
          qrToken: qrToken,
          placed: _source.current().toColumns(),
        );

        if (plan.updates.isNotEmpty) {
          await Future.wait([
            for (final u in plan.updates)
              _writeWithPlaced((withPlaced) => _client
                  .from('sales_order_item')
                  .update(withPlaced ? u.values : _withoutPlaced(u.values))
                  .eq('order_item_id', u.orderItemId)),
          ]);
        }

        if (plan.newRows.isNotEmpty) {
          await _writeWithPlaced((withPlaced) => _client
              .from('sales_order_item')
              .insert(withPlaced ? plan.newRows : [for (final r in plan.newRows) _withoutPlaced(r)]));
        }
      }
    } on SplitTableException {
      // Guest-facing message; must not be wrapped as a generic failure.
      rethrow;
    } catch (e) {
      if (QrExpiredException.matches(e)) throw const QrExpiredException();
      throw Exception('Failed to create order: $e');
    }
  }

  /// Update payment status directly on the header.
  @override
  Future<void> updatePaymentStatus({
    required int tableId,
    required int status,
    int? salesOrderId,
  }) async {
    try {
      final query = _client.from('sales_order_2').update({'payment_status': status});
      if (salesOrderId != null) {
        await query.eq('sales_order_id', salesOrderId);
      } else {
        await query.eq('table_id', tableId).or('payment_status.eq.0,payment_status.eq.1');
      }
    } catch (e) {
      throw Exception('Failed to update payment status: $e');
    }
  }

  @override
  Future<void> completeKdsForSalesOrder(int salesOrderId) async {
    try {
      await _client.rpc('kds_complete_sales_order', params: {'p_sales_order_id': salesOrderId});
    } catch (e) {
      throw Exception('Failed to complete KDS orders for sales order: $e');
    }
  }

  @override
  Future<void> closeTableOrder({required int tableId, required int salesOrderId}) async {
    try {
      await _auditedStaffRpc(
        'web_close_table_order',
        salesOrderId,
        () => updatePaymentStatus(tableId: tableId, status: 2, salesOrderId: salesOrderId),
      );
    } catch (e) {
      throw Exception('Failed to close table order: $e');
    }
  }

  @override
  Future<void> cancelTableOrder(int salesOrderId) async {
    try {
      await _auditedStaffRpc(
        'web_cancel_table_order',
        salesOrderId,
        () => _client.rpc('web_cancel_table_order', params: {'p_sales_order_id': salesOrderId}),
      );
    } catch (e) {
      throw Exception('Failed to cancel table order: $e');
    }
  }

  @override
  Future<int> enqueueOrderSummary(int salesOrderId) async {
    try {
      final queued = await _client.rpc('enqueue_order_summary', params: {'p_sales_order_id': salesOrderId});
      return (queued as num?)?.toInt() ?? 0;
    } catch (e) {
      throw Exception('Failed to print order summary: $e');
    }
  }

  @override
  Stream<List<Map<String, dynamic>>> subscribeToOrderUpdates({int? tableId}) {
    final builder = _client.from('sales_order_2').stream(primaryKey: ['sales_order_id']);

    if (tableId != null) {
      return builder.eq('table_id', tableId).order('created_at', ascending: false);
    }

    return builder.order('created_at', ascending: false);
  }

  @override
  Stream<void> subscribeToActiveOrderChanges(int salesOrderSupabaseId, int salesOrderId) {
    // Local ids are unified (header id == sales_order_id); there is no pending table.
    final orderStream = _client
        .from('sales_order_2')
        .stream(primaryKey: ['sales_order_id'])
        .eq('sales_order_id', salesOrderId);

    final itemStream = _client
        .from('sales_order_item')
        .stream(primaryKey: ['order_item_id'])
        .eq('sales_order_id', salesOrderId);

    return MergeStream([orderStream, itemStream]);
  }

  @override
  Future<SalesOrderModel?> getActiveOrder({required int tableId, String? deviceId}) async {
    try {
      final activeOrderRes = await _client
          .from('sales_order_2')
          .select()
          .eq('table_id', tableId)
          .or('payment_status.eq.0,payment_status.eq.1')
          .maybeSingle();

      if (activeOrderRes == null) return null;

      final finalOrderData = _mapHeader(activeOrderRes);
      final orderId = finalOrderData['sales_order_id'];

      // Line items scoped to the current ordering device. Rows with a NULL
      // web_device_id (POS/waiter-added or pre-device legacy) are intentionally
      // excluded so a guest sees only their own items. A null [deviceId] (the
      // app_config 'filter_orders_by_device' setting is off) returns every line.
      var itemQuery = _client.from('sales_order_item').select().eq('sales_order_id', orderId);
      if (deviceId != null) {
        itemQuery = itemQuery.eq('web_device_id', deviceId);
      }
      final items = await itemQuery;
      final names = await _itemNames(items);
      finalOrderData['sales_order_item'] = items.map((row) => _mapItem(row, names)).toList();

      return SalesOrderModel.fromJson(finalOrderData);
    } catch (e) {
      print('Error fetching active order: $e');
      return null;
    }
  }

  @override
  Future<List<SalesOrderModel>> getOrders({int? tableId}) async {
    var query = _client.from('sales_order_2').select();

    if (tableId != null) {
      query = query.eq('table_id', tableId);
    }

    final response = await query.order('created_at', ascending: false);
    final orders = List<Map<String, dynamic>>.from(response as List);

    final result = <SalesOrderModel>[];
    for (var order in orders) {
      final mapped = _mapHeader(order);
      final items = await _client.from('sales_order_item').select().eq('sales_order_id', mapped['sales_order_id']);
      final names = await _itemNames(items);
      mapped['sales_order_item'] = items.map((row) => _mapItem(row, names)).toList();
      result.add(SalesOrderModel.fromJson(mapped));
    }
    return result;
  }

  @override
  Future<List<SalesOrderModel>> getOpenOrders() async {
    final response = await _client
        .from('sales_order_2')
        .select()
        .or('payment_status.eq.0,payment_status.eq.1');
    final orders = List<Map<String, dynamic>>.from(response as List);
    // Headers only — no line items fetched (coloring needs table_id +
    // payment_status). The confirm dialog fetches items lazily via getActiveOrder.
    return orders.map((row) => SalesOrderModel.fromJson(_mapHeader(row))).toList();
  }

  /// Local schema has no customer table — nickname is an online-only concept.
  @override
  Future<String?> getNicknameByDeviceId(String deviceId) async => null;

  @override
  Future<void> upsertCustomer(String deviceId, String nickname) async {
    // No-op in local mode.
  }

  /// Map a `sales_order_2` row to the JSON shape `SalesOrderModel` expects.
  /// `id` is required non-null by the model and used by CartBloc for the
  /// realtime subscription, so mirror it from `sales_order_id`.
  Map<String, dynamic> _mapHeader(Map<String, dynamic> row) {
    final data = Map<String, dynamic>.from(row);
    data['id'] = (row['sales_order_id'] as num).toInt();
    return data;
  }

  /// `item_desc` for lines whose item isn't on the web menu (size/variant picks
  /// swap the line to the size's own barcode), so they don't show as unknown.
  Future<Map<String, String>> _itemNames(List<Map<String, dynamic>> rows) async {
    final barcodes = rows
        .where((r) => r['base_variant_barcode'] != null)
        .map((r) => r['item_barcode'] as String?)
        .whereType<String>()
        .toSet()
        .toList();
    if (barcodes.isEmpty) return const {};
    try {
      final res = await _client.from('item').select('barcode, item_desc').inFilter('barcode', barcodes);
      return {for (final r in res) r['barcode'] as String: (r['item_desc'] as String?) ?? ''};
    } catch (_) {
      return const {};
    }
  }

  /// Map a `sales_order_item` row to the JSON shape `SalesOrderItemModel`
  /// expects. Coerce NUMERIC quantity to int and tag as Accepted (no pending).
  Map<String, dynamic> _mapItem(Map<String, dynamic> row, [Map<String, String> names = const {}]) {
    final item = Map<String, dynamic>.from(row);
    final name = names[row['item_barcode']];
    if (name != null) item['item_name'] = name;
    final quantity = (row['quantity'] as num).toInt();
    final amount = (row['amount'] as num).toDouble();
    item['quantity'] = quantity;
    item['amount'] = quantity > 0 ? (amount / quantity) : amount;
    item['item_barcode'] = row['item_barcode'] ?? '';
    item['status'] = 'Accepted';
    item['nickname'] = row['customer_name'] ?? '';
    return item;
  }
}
