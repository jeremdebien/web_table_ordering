import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web_table_ordering/core/errors/app_error.dart';
import 'package:web_table_ordering/core/widgets/error_panel.dart';

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child)));

void main() {
  final network = AppError.from('ClientException: XMLHttpRequest error.');

  testWidgets('shows title, cause, steps and code; Try again calls onRetry', (tester) async {
    var retried = 0;
    await tester.pumpWidget(_host(ErrorPanel(
      title: "Couldn't load the menu",
      error: network,
      audience: ErrorAudience.guest,
      onRetry: () => retried++,
    )));

    expect(find.text("Couldn't load the menu"), findsOneWidget);
    expect(find.text(network.guestCause), findsOneWidget);
    expect(find.text('Connect to the store Wi-Fi.'), findsOneWidget);
    expect(find.text('Error code: NET-01'), findsOneWidget);

    await tester.tap(find.text('Try again'));
    expect(retried, 1);
  });

  testWidgets('guests never see the raw error text', (tester) async {
    await tester.pumpWidget(_host(ErrorPanel(title: 'x', error: network, audience: ErrorAudience.guest)));
    expect(find.text('· Details'), findsNothing);
    expect(find.textContaining('XMLHttpRequest'), findsNothing);
  });

  testWidgets('staff can open Details to read the raw error', (tester) async {
    await tester.pumpWidget(_host(ErrorPanel(title: 'x', error: network, audience: ErrorAudience.staff)));
    expect(find.textContaining('XMLHttpRequest'), findsNothing);
    await tester.tap(find.text('· Details'));
    await tester.pump();
    expect(find.textContaining('XMLHttpRequest'), findsOneWidget);
  });

  testWidgets('no Try again for a non-retryable error unless forced', (tester) async {
    await tester.pumpWidget(_host(ErrorPanel(
      title: 'x',
      error: const AppError.splitTable(),
      onRetry: () {},
    )));
    expect(find.text('Try again'), findsNothing);

    await tester.pumpWidget(_host(ErrorPanel(
      title: 'x',
      error: const AppError.splitTable(),
      onRetry: () {},
      forceRetry: true,
    )));
    expect(find.text('Try again'), findsOneWidget);
  });

  testWidgets('action button runs onAction', (tester) async {
    var removed = false;
    await tester.pumpWidget(_host(ErrorPanel(
      title: 'Some items are no longer available',
      error: const AppError.itemsUnavailable(),
      layout: ErrorPanelLayout.compact,
      actionLabel: 'Remove unavailable items',
      onAction: () => removed = true,
    )));
    await tester.tap(find.text('Remove unavailable items'));
    expect(removed, isTrue);
  });

  testWidgets('icon follows the error kind: Wi-Fi only for connection problems', (tester) async {
    await tester.pumpWidget(_host(ErrorPanel(title: 'x', error: network)));
    expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);

    final server = AppError.from('PostgrestException(message: boom, code: 57P01)');
    await tester.pumpWidget(_host(ErrorPanel(title: 'x', error: server)));
    expect(find.byIcon(Icons.wifi_off_rounded), findsNothing);
    expect(find.byIcon(Icons.dns_rounded), findsOneWidget);

    // An explicit icon still wins.
    await tester.pumpWidget(_host(ErrorPanel(title: 'x', error: server, icon: Icons.receipt_long_rounded)));
    expect(find.byIcon(Icons.receipt_long_rounded), findsOneWidget);
  });

  testWidgets('compact layout starts with steps collapsed and expands on tap', (tester) async {
    await tester.pumpWidget(_host(ErrorPanel(
      title: 'x',
      error: network,
      audience: ErrorAudience.guest,
      layout: ErrorPanelLayout.compact,
    )));
    expect(find.text('Connect to the store Wi-Fi.'), findsNothing);
    await tester.tap(find.text('What can I try?'));
    await tester.pump();
    expect(find.text('Connect to the store Wi-Fi.'), findsOneWidget);
  });
}
