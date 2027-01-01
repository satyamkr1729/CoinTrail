import 'package:flutter/foundation.dart';

import 'payment_mode.dart';
import 'transaction_category.dart';

@immutable
class TransactionFilterOptions {
  const TransactionFilterOptions()
    : direction = null,
      categories = null,
      paymentModes = null;

  TransactionFilterOptions.selected({
    this.direction,
    Set<TransactionCategory>? categories,
    Set<PaymentMode>? paymentModes,
  }) : assert(categories == null || categories.isNotEmpty),
       categories = categories == null ? null : Set.unmodifiable(categories),
       paymentModes = paymentModes == null || paymentModes.isEmpty
           ? null
           : Set.unmodifiable(paymentModes);

  final TransactionDirection? direction;
  final Set<TransactionCategory>? categories;
  final Set<PaymentMode>? paymentModes;

  bool get isActive =>
      direction != null || categories != null || paymentModes != null;

  @override
  bool operator ==(Object other) =>
      other is TransactionFilterOptions &&
      other.direction == direction &&
      setEquals(other.categories, categories) &&
      setEquals(other.paymentModes, paymentModes);

  @override
  int get hashCode => Object.hash(
    direction,
    categories == null ? null : Object.hashAllUnordered(categories!),
    paymentModes == null ? null : Object.hashAllUnordered(paymentModes!),
  );
}
