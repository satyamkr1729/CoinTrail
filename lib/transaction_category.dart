enum TransactionDirection {
  debit('Debit'),
  credit('Credit');

  const TransactionDirection(this.label);
  final String label;

  static TransactionDirection fromJson(String? value) =>
      value == null ? debit : values.byName(value);
}

enum TransactionCategory {
  groceries('groceries', 'Groceries', TransactionDirection.debit),
  dailyConsumables(
    'daily_consumables',
    'Daily Consumables',
    TransactionDirection.debit,
  ),
  foodAndDining('food_and_dining', 'Food & Dining', TransactionDirection.debit),
  transportation(
    'transportation',
    'Transportation',
    TransactionDirection.debit,
  ),
  fuel('fuel', 'Fuel', TransactionDirection.debit),
  billsAndUtilities(
    'bills_and_utilities',
    'Bills & Utilities',
    TransactionDirection.debit,
  ),
  rent('rent', 'Rent', TransactionDirection.debit),
  shopping('shopping', 'Shopping', TransactionDirection.debit),
  subscriptions('subscriptions', 'Subscriptions', TransactionDirection.debit),
  entertainment('entertainment', 'Entertainment', TransactionDirection.debit),
  gifts('gifts', 'Gifts', TransactionDirection.debit),
  travel('travel', 'Travel', TransactionDirection.debit),
  education('education', 'Education', TransactionDirection.debit),
  insurance('insurance', 'Insurance', TransactionDirection.debit),
  investments('investments', 'Investments', TransactionDirection.debit),
  salary('salary', 'Salary', TransactionDirection.credit),
  refunds('refunds', 'Refunds', TransactionDirection.credit),
  others('others', 'Others');

  const TransactionCategory(this.id, this.label, [this._direction]);

  final String id;
  final String label;
  final TransactionDirection? _direction;

  static TransactionCategory fromId(String id) =>
      values.firstWhere((category) => category.id == id);

  bool supportsDirection(TransactionDirection direction) =>
      _direction == null || _direction == direction;

  static List<TransactionCategory> forDirection(
    TransactionDirection direction,
  ) => [
    for (final category in values)
      if (category.supportsDirection(direction)) category,
  ];
}
