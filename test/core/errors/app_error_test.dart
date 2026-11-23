import 'package:flutter_test/flutter_test.dart';
import 'package:web_table_ordering/core/config/app_variant.dart';
import 'package:web_table_ordering/core/errors/app_error.dart';
import 'package:web_table_ordering/features/orders/presentation/bloc/cart_bloc.dart';
import 'package:web_table_ordering/features/orders/data/datasources/orders_data_source.dart';
import 'package:web_table_ordering/features/orders/presentation/widgets/cart_summary.dart' show submitErrorFor;

void main() {
  group('AppError.from classifies real error strings', () {
    test('browser network failure -> NET-01, retryable, no response', () {
      final e = AppError.from(
          'Exception: Failed to fetch table: ClientException: XMLHttpRequest error., uri=http://192.168.0.20:8000/rest/v1/tables');
      expect(e.kind, AppErrorKind.network);
      expect(e.code, 'NET-01');
      expect(e.retryable, isTrue);
      expect(e.isNoResponse, isTrue);
    });

    test('"Failed to fetch table" wrapper alone is not mistaken for network', () {
      final e = AppError.from(
          'Exception: Failed to fetch table: PostgrestException(message: terminating connection, code: 57P01, details: null, hint: null)');
      expect(e.kind, AppErrorKind.server);
      expect(e.code, 'SRV-01');
      expect(e.isNoResponse, isFalse);
    });

    test('timeout -> NET-02', () {
      expect(AppError.from('TimeoutException after 0:00:06.000000: Future not completed').code, 'NET-02');
    });

    test('PGRST116 / unknown table name -> not found, not retryable', () {
      final a = AppError.from('PostgrestException(message: JSON object requested, code: PGRST116, details: The result contains 0 rows)');
      final b = AppError.from('Exception: Failed to fetch table by name: Exception: Table "ZZ9" not found.');
      expect(a.kind, AppErrorKind.notFound);
      expect(b.kind, AppErrorKind.notFound);
      expect(a.retryable, isFalse);
    });

    test('401 from the PIN function -> forbidden', () {
      expect(AppError.from('FunctionException(status: 401, details: {error: x})').kind, AppErrorKind.forbidden);
    });

    test('anything else -> ERR-00, keeps the raw text for staff details', () {
      final e = AppError.from('StateError: boom');
      expect(e.code, 'ERR-00');
      expect(e.raw, 'StateError: boom');
    });
  });

  group('submit failures map to the guest-facing errors', () {
    test('split table', () {
      expect(submitErrorFor(SplitTableException.friendlyMessage).code, 'ORD-01');
    });
    test('unavailable items', () {
      expect(submitErrorFor(CartBloc.unavailableItemsMessage).code, 'ORD-02');
    });
    test('network', () {
      expect(submitErrorFor('ClientException: Failed to fetch').kind, AppErrorKind.network);
    });
  });

  test('kiosk and waiter builds default to staff audience', () {
    addTearDown(() => AppVariant.current = AppVariant.web);
    AppVariant.current = AppVariant.web;
    expect(AppError.defaultAudience, ErrorAudience.guest);
    AppVariant.current = AppVariant.kiosk;
    expect(AppError.defaultAudience, ErrorAudience.staff);
    AppVariant.current = AppVariant.waiter;
    expect(AppError.defaultAudience, ErrorAudience.staff);
  });
}
