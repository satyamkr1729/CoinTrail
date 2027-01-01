import 'dart:convert';

import 'package:cointrail/payment_mode.dart';
import 'package:cointrail/saved_filters.dart';
import 'package:cointrail/transaction_category.dart';
import 'package:cointrail/transaction_filter_options.dart';
import 'package:cointrail/workspace.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

final _food = SavedFilter(
  id: 'food',
  name: ' Food spends ',
  options: TransactionFilterOptions.selected(
    direction: TransactionDirection.debit,
    categories: {
      TransactionCategory.groceries,
      TransactionCategory.foodAndDining,
    },
    paymentModes: {PaymentMode.upi},
  ),
);
final _income = SavedFilter(
  id: 'income',
  name: 'Income',
  options: TransactionFilterOptions.selected(
    direction: TransactionDirection.credit,
  ),
);

List<String> _captureLogs() {
  final logs = <String>[];
  final previous = debugPrint;
  debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
  addTearDown(() => debugPrint = previous);
  return logs;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Stores filters in order with their default', () async {
    final logs = _captureLogs();
    final rows = <String, String>{};
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(CointrailStore.channel, (call) async {
      switch (call.method) {
        case 'listValues':
          return [
            for (final row in rows.entries)
              if (row.key.startsWith(call.arguments['prefix'] as String))
                row.value,
          ];
        case 'writeValue':
          rows[call.arguments['key'] as String] =
              call.arguments['value'] as String;
          return null;
        default:
          throw StateError('Unexpected storage request: ${call.method}');
      }
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(CointrailStore.channel, null),
    );
    const store = CointrailStore();
    expect((await store.savedFilterSettings()).filters, isEmpty);

    await store.saveSavedFilterSettings(
      SavedFilterSettings(filters: [_food, _income], defaultId: 'income'),
    );
    final loaded = await store.savedFilterSettings();
    expect(loaded.filters.map((filter) => filter.name), [
      'Food spends',
      'Income',
    ]);
    expect(loaded.filters.first.options, _food.options);
    expect(loaded.defaultFilter!.options, _income.options);
    expect((await store.categoryRuleSettings()).rules, isEmpty);
    expect(logs.single, contains('INFO saved_filters.saved'));
    expect(logs.single, isNot(contains('Food')));
  });

  test('Skips unreadable filters without losing the others', () {
    final logs = _captureLogs();
    Map<String, dynamic> changed(Map<String, Object?> values) => {
      ..._food.toJson(),
      'id': 'changed',
      ...values,
    };
    final settings = SavedFilterSettings.fromJson(
      jsonDecode(
        jsonEncode({
          'defaultId': 'changed',
          'filters': [
            changed({
              'categories': ['groceries', 'unknown'],
            }),
            changed({
              'paymentModes': ['unknown'],
            }),
            changed({'direction': 'unknown'}),
            changed({'name': ' '}),
            {'id': 'empty', 'name': 'Empty'},
            'text',
            _income.toJson(),
          ],
        }),
      ) as Map<String, dynamic>,
    );
    expect(settings.filters.single.id, 'income');
    expect(settings.defaultId, isNull);
    expect(
      logs.where((line) => line.contains('ERROR saved_filters.entry_skipped')),
      hasLength(6),
    );
    expect(logs.join(), isNot(contains('Food')));
    expect(SavedFilterSettings.fromJson({'filters': 'text'}).filters, isEmpty);
  });

  test('Adds, replaces, and removes filters', () {
    var settings = SavedFilterSettings()
        .withFilter(_food)
        .withFilter(_income)
        .withDefault('food');
    settings = settings.withFilter(
      SavedFilter(id: 'food', name: 'Meals', options: _food.options),
    );
    expect(settings.filters.map((filter) => filter.name), ['Meals', 'Income']);
    expect(settings.defaultId, 'food');
    expect(settings.withDefault(null).defaultId, isNull);
    expect(settings.without({'income'}).defaultId, 'food');

    settings = settings.without({'food'});
    expect(settings.filters.single.id, 'income');
    expect(settings.defaultId, isNull);
  });

  test('Requires a unique name that is not reserved', () {
    final settings = SavedFilterSettings(filters: [_food, _income]);
    expect(settings.nameError('  ', id: 'new'), 'Enter a filter name.');
    for (final name in ['no filter', ' CUSTOM ']) {
      expect(settings.nameError(name, id: 'new'), contains('reserved'));
    }
    expect(settings.nameError(' INCOME ', id: 'new'), contains('already'));
    expect(settings.nameError('income', id: 'income'), isNull);
    expect(settings.nameError('Travel', id: 'new'), isNull);
    expect(
      () => SavedFilter(
        id: 'all',
        name: 'All',
        options: const TransactionFilterOptions(),
      ),
      throwsFormatException,
    );
  });
}
