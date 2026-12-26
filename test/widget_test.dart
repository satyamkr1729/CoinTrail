import 'package:cointrail/main.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('Pages through the demo inbox and opens a sample', (
    tester,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      CointrailStore.channel,
      (call) async => switch (call.method) {
        'listValues' || 'listTransactions' => <String>[],
        _ => throw StateError('Unexpected storage request: ${call.method}'),
      },
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
    );

    await tester.pumpWidget(const MyApp());
    await tester.pumpAndSettle();
    expect(find.text('Card payment at Northstar Coffee'), findsOneWidget);

    final next = find.byTooltip('Next page');
    await tester.scrollUntilVisible(
      next,
      150,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Page 1 of 2'), findsOneWidget);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('Page 2 of 2'), findsOneWidget);
    expect(find.text('Card payment at Northstar Coffee'), findsNothing);

    await tester.tap(find.text('Card payment at River Books'));
    await tester.pumpAndSettle();
    expect(find.text('Create rule'), findsOneWidget);
    expect(find.text('Test rules'), findsOneWidget);
  });
}
