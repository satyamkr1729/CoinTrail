import 'dart:async';
import 'dart:math';

import 'package:cointrail/payment_mode.dart';
import 'package:cointrail/saved_filters.dart';
import 'package:cointrail/saved_filters_page.dart';
import 'package:cointrail/transaction_category.dart';
import 'package:cointrail/transaction_filter_options.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final _food = SavedFilter(
  id: 'food',
  name: 'Food spends',
  options: TransactionFilterOptions.selected(
    direction: TransactionDirection.debit,
    categories: const {
      TransactionCategory.groceries,
      TransactionCategory.foodAndDining,
      TransactionCategory.dailyConsumables,
    },
  ),
);
final _income = SavedFilter(
  id: 'income',
  name: 'Income',
  options: TransactionFilterOptions.selected(
    direction: TransactionDirection.credit,
    paymentModes: const {PaymentMode.upi},
  ),
);

/// Opens the page from another route and returns each successful save.
Future<List<SavedFilterSettings>> _openPage(
  WidgetTester tester, {
  List<SavedFilter>? filters,
  String? defaultId,
  Future<void> Function()? onSave,
  Size size = const Size(600, 1200),
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(tester.view.reset);
  final saves = <SavedFilterSettings>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => SavedFiltersPage(
                settings: SavedFilterSettings(
                  filters: filters ?? [_food, _income],
                  defaultId: defaultId,
                ),
                onSave: (settings) async {
                  await onSave?.call();
                  saves.add(settings);
                },
              ),
            ),
          ),
          child: const Text('Open'),
        ),
      ),
    ),
  );
  await _tap(tester, find.text('Open'));
  return saves;
}

List<String> _recordLogs() {
  final logs = <String>[];
  final previousDebugPrint = debugPrint;
  debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
  addTearDown(() => debugPrint = previousDebugPrint);
  return logs;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _longPress(WidgetTester tester, String name) async {
  await tester.longPress(find.text(name));
  await tester.pumpAndSettle();
}

Future<void> _swipe(WidgetTester tester, String name, double dx) async {
  await tester.drag(find.text(name), Offset(dx, 0));
  await tester.pumpAndSettle();
}

Future<void> _goBack(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

Future<void> _dismissSaveError(WidgetTester tester) async {
  expect(find.text(_saveError), findsOneWidget);
  await tester.pump(const Duration(seconds: 4));
  await tester.pumpAndSettle();
  expect(find.text(_saveError), findsNothing);
}

Future<void> _startCreating(WidgetTester tester) async {
  await _tap(tester, _create);
  await _tap(tester, find.widgetWithText(ChoiceChip, 'Debit'));
  await _tap(tester, _apply);
}

Future<void> _saveName(WidgetTester tester, String name) async {
  await tester.enterText(_nameField, name);
  await _tap(tester, find.byTooltip('Save filter'));
}

IconButton _button(WidgetTester tester, String tooltip) => tester.widget(
  find
      .ancestor(of: find.byTooltip(tooltip), matching: find.byType(IconButton))
      .first,
);

bool _isChosen(WidgetTester tester, String label) => tester
    .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, label).first)
    .selected;

List<String> _names(SavedFilterSettings settings) => [
  for (final filter in settings.filters) filter.name,
];

final _page = find.byType(SavedFiltersPage);
final _create = find.byTooltip('Create saved filter');
final _apply = find.byTooltip('Apply filters');
final _nameField = find.byType(TextField);
final _defaultStar = find.byWidgetPredicate(
  (widget) => widget is Icon && widget.semanticLabel == 'Default',
);
final _dialogDelete = find.widgetWithText(FilledButton, 'Delete');
const _saveError = 'Couldn’t save your filters. Try again.';

void main() {
  testWidgets('Lists filters in order with summaries and the default', (
    tester,
  ) async {
    await _openPage(tester, defaultId: 'income');
    expect(find.widgetWithText(AppBar, 'Saved Filters'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Food spends')).dy,
      lessThan(tester.getTopLeft(find.text('Income')).dy),
    );
    expect(find.text('Debit · 3 categories'), findsOneWidget);
    expect(find.text('Credit · UPI'), findsOneWidget);
    expect(
      find.descendant(
        of: find.widgetWithText(Card, 'Income'),
        matching: _defaultStar,
      ),
      findsOneWidget,
    );
    final semantics = tester.ensureSemantics();
    await tester.pump();
    expect(find.bySemanticsLabel(RegExp('Income[^]*Default')), findsOneWidget);
    semantics.dispose();
  });

  for (final size in const [Size(400, 800), Size(1200, 800)]) {
    testWidgets('Keeps the actions inside the column at ${size.width}', (
      tester,
    ) async {
      await _openPage(tester, size: size);
      final columnRight = size.width / 2 + min(size.width, 760) / 2;
      expect(
        tester.getBottomRight(find.byType(FloatingActionButton)),
        offsetMoreOrLessEquals(Offset(columnRight - 16, size.height - 16)),
      );

      await _longPress(tester, 'Income');
      final bar = tester.getRect(
        find.ancestor(
          of: find.byTooltip('Set as default'),
          matching: find.byWidgetPredicate(
            (widget) => widget is Material && widget.elevation > 0,
          ),
        ),
      );
      expect(bar.center.dx, moreOrLessEquals(size.width / 2));
      expect(bar.bottom, moreOrLessEquals(size.height - 16));
    });
  }

  testWidgets('Creates a filter only once it is named', (tester) async {
    final saves = await _openPage(tester, filters: []);
    expect(find.text('No saved filters yet.'), findsOneWidget);

    await _tap(tester, _create);
    await _goBack(tester);
    expect(_nameField, findsNothing);

    await _startCreating(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('No saved filters yet.'), findsNothing);
    expect(_create, findsNothing);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(saves, isEmpty);

    await _saveName(tester, '  Spends  ');
    final created = saves.single.filters.single;
    expect(created.id, isNotEmpty);
    expect(created.name, 'Spends');
    expect(
      created.options,
      TransactionFilterOptions.selected(direction: TransactionDirection.debit),
    );
    expect(_nameField, findsNothing);
    expect(find.text('Spends'), findsOneWidget);
    expect(_create, findsOneWidget);
  });

  testWidgets('Scrolls to the name field of a new filter', (tester) async {
    await _openPage(
      tester,
      size: const Size(600, 500),
      filters: [
        for (var index = 0; index < 20; index++)
          SavedFilter(
            id: '$index',
            name: 'Filter $index',
            options: _food.options,
          ),
      ],
    );
    await _startCreating(tester);
    expect(_nameField.hitTestable(), findsOneWidget);
    expect(
      tester.getTopLeft(_nameField).dy,
      greaterThan(tester.getBottomLeft(find.text('Filter 19')).dy),
    );
  });

  testWidgets('Edits the filters and name together', (tester) async {
    final saves = await _openPage(tester, defaultId: 'food');
    await _tap(tester, find.text('Food spends'));
    expect(_isChosen(tester, 'Debit'), isTrue);
    expect(_isChosen(tester, 'Specific Categories'), isTrue);
    await _tap(tester, find.widgetWithText(ChoiceChip, 'All Categories'));
    await _tap(tester, _apply);

    expect(tester.widget<TextField>(_nameField).controller!.text, _food.name);
    expect(
      tester.getTopLeft(_nameField).dy,
      lessThan(tester.getTopLeft(find.text('Income')).dy),
    );
    expect(saves, isEmpty);
    await tester.enterText(_nameField, 'All spends');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    final settings = saves.single;
    expect(_names(settings), ['All spends', 'Income']);
    expect(settings.filters.first.id, 'food');
    expect(
      settings.filters.first.options,
      TransactionFilterOptions.selected(direction: TransactionDirection.debit),
    );
    expect(settings.defaultId, 'food');
    expect(find.text('All spends'), findsOneWidget);
  });

  testWidgets('Cancelling the name leaves filters unchanged', (tester) async {
    final saves = await _openPage(tester);
    await _startCreating(tester);
    await tester.enterText(_nameField, 'Unwanted');
    await _tap(tester, find.byTooltip('Cancel'));
    expect(_nameField, findsNothing);
    expect(find.text('Unwanted'), findsNothing);

    await _tap(tester, find.text('Income'));
    await _tap(tester, find.widgetWithText(ChoiceChip, 'Debit'));
    await _tap(tester, _apply);
    await tester.enterText(_nameField, 'Changed');
    await _tap(tester, find.byTooltip('Cancel'));
    expect(find.text('Income'), findsOneWidget);
    expect(find.text('Credit · UPI'), findsOneWidget);
    expect(saves, isEmpty);
  });

  testWidgets('Rejects empty, reserved and duplicate names', (tester) async {
    final saves = await _openPage(tester);
    await _startCreating(tester);
    const reserved = 'This name is reserved. Choose another.';
    for (final (name, error) in [
      ('   ', 'Enter a filter name.'),
      ('no FILTER', reserved),
      (' custom ', reserved),
      ('INCOME', 'A saved filter already has this name.'),
    ]) {
      await _saveName(tester, name);
      expect(find.text(error), findsOneWidget, reason: name);
      await tester.enterText(_nameField, 'Other');
      await tester.pump();
      expect(find.text(error), findsNothing);
    }
    expect(saves, isEmpty);
    await _saveName(tester, 'Other');
    expect(_names(saves.single), ['Food spends', 'Income', 'Other']);
  });

  testWidgets('Clear resets the open sheet and Apply needs a filter', (
    tester,
  ) async {
    await _openPage(tester);
    await _tap(tester, _create);
    expect(_button(tester, 'Apply filters').onPressed, isNull);
    await _goBack(tester);

    await _tap(tester, find.text('Income'));
    await _tap(tester, find.byTooltip('Clear filters'));
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(_isChosen(tester, 'Credit'), isFalse);
    expect(
      tester
          .widget<FilterChip>(find.widgetWithText(FilterChip, 'UPI'))
          .selected,
      isFalse,
    );
    expect(_button(tester, 'Apply filters').onPressed, isNull);
    expect(_button(tester, 'Clear filters').onPressed, isNull);

    await _tap(tester, find.widgetWithText(ChoiceChip, 'Debit'));
    await _tap(tester, _apply);
    expect(_nameField, findsOneWidget);
  });

  testWidgets('Sets and removes the default from the selection', (
    tester,
  ) async {
    final saves = await _openPage(tester);
    await _longPress(tester, 'Food spends');
    expect(_create, findsNothing);
    expect(
      tester.getCenter(find.byTooltip('Set as default')).dx,
      moreOrLessEquals(300),
    );

    await _tap(tester, find.text('Income'));
    expect(find.byType(BottomSheet), findsNothing);
    expect(_button(tester, 'Set as default').onPressed, isNull);
    await _tap(tester, find.text('Food spends'));
    await _tap(tester, find.byTooltip('Set as default'));
    expect(saves.last.defaultId, 'income');
    expect(find.byType(Checkbox), findsNothing);
    expect(_defaultStar, findsOneWidget);
    expect(_create, findsOneWidget);

    await _longPress(tester, 'Income');
    await _tap(tester, find.byTooltip('Remove default'));
    expect(saves, hasLength(2));
    expect(saves.last.defaultId, isNull);
    expect(_defaultStar, findsNothing);
  });

  testWidgets('Deletes the selected filters after confirmation', (
    tester,
  ) async {
    final saves = await _openPage(tester, defaultId: 'food');
    await _longPress(tester, 'Food spends');
    await _tap(tester, find.text('Income'));
    await _tap(tester, find.byTooltip('Delete'));
    expect(find.text('Delete 2 saved filters?'), findsOneWidget);
    await _tap(tester, find.widgetWithText(TextButton, 'Cancel'));
    expect(saves, isEmpty);
    expect(find.byType(Checkbox), findsNWidgets(2));

    await _tap(tester, find.byTooltip('Delete'));
    await _tap(tester, _dialogDelete);
    expect(saves.single.filters, isEmpty);
    expect(saves.single.defaultId, isNull);
    expect(find.text('No saved filters yet.'), findsOneWidget);
    expect(_create, findsOneWidget);
  });

  testWidgets('Swipes left to delete after confirmation', (tester) async {
    final saves = await _openPage(tester, defaultId: 'food');
    final position = tester.getTopLeft(find.text('Food spends'));
    await _swipe(tester, 'Food spends', -400);
    expect(find.text('Delete saved filter?'), findsOneWidget);
    await _tap(tester, find.widgetWithText(TextButton, 'Cancel'));
    expect(saves, isEmpty);
    expect(tester.getTopLeft(find.text('Food spends')), position);

    await _swipe(tester, 'Food spends', -400);
    await _tap(tester, _dialogDelete);
    expect(_names(saves.single), ['Income']);
    expect(saves.single.defaultId, isNull);
    expect(find.text('Food spends'), findsNothing);
  });

  testWidgets('Swipes right to toggle the default', (tester) async {
    final saves = await _openPage(tester);
    final position = tester.getTopLeft(find.text('Income'));
    await _swipe(tester, 'Income', 400);
    expect(saves.last.defaultId, 'income');
    expect(_defaultStar, findsOneWidget);
    expect(tester.getTopLeft(find.text('Income')), position);

    await _swipe(tester, 'Income', 400);
    expect(saves, hasLength(2));
    expect(saves.last.defaultId, isNull);
    expect(_defaultStar, findsNothing);
  });

  testWidgets('Ignores swipes while selecting or naming', (tester) async {
    final saves = await _openPage(tester);
    await _longPress(tester, 'Food spends');
    await _swipe(tester, 'Income', 400);
    await _swipe(tester, 'Income', -400);
    await _tap(tester, find.byTooltip('Cancel'));

    await _startCreating(tester);
    await _swipe(tester, 'Income', 400);
    await _swipe(tester, 'Income', -400);
    expect(find.byType(AlertDialog), findsNothing);
    expect(saves, isEmpty);
  });

  testWidgets('Offers the swipe actions to screen readers', (tester) async {
    final semantics = tester.ensureSemantics();
    final saves = await _openPage(tester, defaultId: 'food');
    void perform(String name, String action) => tester.semantics.customAction(
      find.semantics.byLabel(RegExp(name)),
      CustomSemanticsAction(label: action),
    );

    perform('Income', 'Set as default');
    await tester.pumpAndSettle();
    expect(saves.last.defaultId, 'income');
    perform('Income', 'Remove default');
    await tester.pumpAndSettle();
    expect(saves.last.defaultId, isNull);
    perform('Income', 'Delete saved filter');
    await tester.pumpAndSettle();
    await _tap(tester, _dialogDelete);
    expect(_names(saves.last), ['Food spends']);
    semantics.dispose();
  });

  testWidgets('Back clears the selection before leaving', (tester) async {
    await _openPage(tester);
    await _longPress(tester, 'Income');
    await _goBack(tester);
    expect(_page, findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);
    await _goBack(tester);
    expect(_page, findsNothing);
  });

  testWidgets('Blocks leaving and other changes while saving', (tester) async {
    final pending = Completer<void>();
    final saves = await _openPage(tester, onSave: () => pending.future);
    await _swipe(tester, 'Income', 400);
    await _goBack(tester);
    expect(_page, findsOneWidget);
    await _tap(tester, find.text('Food spends'));
    await _tap(tester, _create);
    expect(find.byType(BottomSheet), findsNothing);
    expect(_defaultStar, findsNothing);

    pending.complete();
    await tester.pumpAndSettle();
    expect(saves.single.defaultId, 'income');
    await _goBack(tester);
    expect(_page, findsNothing);
  });

  testWidgets('Keeps the data, name and selection when saving fails', (
    tester,
  ) async {
    var fail = true;
    final saves = await _openPage(
      tester,
      onSave: () async {
        if (fail) throw StateError('disk');
      },
    );
    await _startCreating(tester);
    await _saveName(tester, 'Spends');
    await _dismissSaveError(tester);
    expect(tester.widget<TextField>(_nameField).controller!.text, 'Spends');
    fail = false;
    await _tap(tester, find.byTooltip('Save filter'));
    expect(_names(saves.single), ['Food spends', 'Income', 'Spends']);

    fail = true;
    await _longPress(tester, 'Income');
    await _tap(tester, find.byTooltip('Delete'));
    await _tap(tester, _dialogDelete);
    expect(find.text('Income'), findsOneWidget);
    expect(tester.widget<Checkbox>(find.byType(Checkbox).at(1)).value, isTrue);
    await _dismissSaveError(tester);
    await _tap(tester, find.byTooltip('Set as default'));
    expect(find.text(_saveError), findsOneWidget);
    expect(_defaultStar, findsNothing);
    expect(saves, hasLength(1));
  });

  testWidgets('Logs outcomes and failures without filter names', (
    tester,
  ) async {
    final logs = _recordLogs();
    var fail = false;
    await _openPage(
      tester,
      onSave: () async {
        if (fail) throw StateError('disk');
      },
    );
    await _startCreating(tester);
    await _saveName(tester, 'Income');
    await _saveName(tester, 'Secret plan');
    await _tap(tester, find.text('Secret plan'));
    await _tap(tester, _apply);
    await _tap(tester, find.byTooltip('Save filter'));
    await _swipe(tester, 'Secret plan', 400);
    await _swipe(tester, 'Secret plan', -400);
    await _tap(tester, _dialogDelete);
    fail = true;
    await _swipe(tester, 'Income', 400);

    expect(logs.where((log) => log.contains('create_opened')), [
      'Cointrail DEBUG saved_filters.create_opened {"filters":2}',
    ]);
    for (final event in [
      'DEBUG saved_filters.naming_started',
      'DEBUG saved_filters.name_rejected',
      'DEBUG saved_filters.save_started',
      'INFO saved_filters.created',
      'INFO saved_filters.updated',
      'INFO saved_filters.default_changed',
      'INFO saved_filters.deleted',
      'ERROR saved_filters.save_failed',
    ]) {
      expect(logs, contains(startsWith('Cointrail $event')));
    }
    for (final name in ['Secret plan', 'Income', 'Food spends']) {
      expect(logs.join('\n'), isNot(contains(name)));
    }
  });

  testWidgets('Fits a narrow screen with large text', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _openPage(
      tester,
      size: const Size(320, 640),
      defaultId: 'food',
      filters: [
        SavedFilter(
          id: 'food',
          name: 'A long filter name that needs several lines to be shown',
          options: TransactionFilterOptions.selected(
            direction: TransactionDirection.debit,
            categories: const {
              TransactionCategory.dailyConsumables,
              TransactionCategory.billsAndUtilities,
            },
            paymentModes: PaymentMode.values.toSet(),
          ),
        ),
        _income,
      ],
    );
    await tester.ensureVisible(find.text('Income'));
    await _longPress(tester, 'Income');
    await _tap(tester, find.byTooltip('Delete'));
    await _tap(tester, find.widgetWithText(TextButton, 'Cancel'));
    await _tap(tester, find.byTooltip('Cancel'));
    await _startCreating(tester);
    await _saveName(tester, 'income');
    expect(
      find.text('A saved filter already has this name.').hitTestable(),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
