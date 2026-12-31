import 'package:material_ui/material_ui.dart';

import 'transaction_category.dart';

class CategoryIcon extends StatelessWidget {
  const CategoryIcon(this.category, {super.key, this.size = 20});

  final TransactionCategory category;
  final double size;

  @override
  Widget build(BuildContext context) {
    final (icon, color) = _appearance(category);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Icon(
      icon,
      size: size,
      color: isDark ? color.shade300 : color.shade800,
    );
  }
}

class CategoryLabel extends StatelessWidget {
  const CategoryLabel(this.category, {super.key});

  final TransactionCategory category;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      CategoryIcon(category),
      const SizedBox(width: 12),
      Flexible(child: Text(category.label, overflow: TextOverflow.ellipsis)),
    ],
  );
}

(IconData, MaterialColor) _appearance(
  TransactionCategory category,
) => switch (category) {
  TransactionCategory.groceries => (Icons.shopping_cart_outlined, Colors.green),
  TransactionCategory.dailyConsumables => (Icons.egg_outlined, Colors.teal),
  TransactionCategory.foodAndDining => (
    Icons.restaurant_outlined,
    Colors.orange,
  ),
  TransactionCategory.transportation => (
    Icons.directions_bus_outlined,
    Colors.blue,
  ),
  TransactionCategory.fuel => (
    Icons.local_gas_station_outlined,
    Colors.deepOrange,
  ),
  TransactionCategory.billsAndUtilities => (
    Icons.receipt_long_outlined,
    Colors.amber,
  ),
  TransactionCategory.rent => (Icons.house_outlined, Colors.brown),
  TransactionCategory.shopping => (Icons.shopping_bag_outlined, Colors.purple),
  TransactionCategory.subscriptions => (
    Icons.repeat_rounded,
    Colors.deepPurple,
  ),
  TransactionCategory.entertainment => (Icons.movie_outlined, Colors.red),
  TransactionCategory.gifts => (Icons.card_giftcard_outlined, Colors.pink),
  TransactionCategory.travel => (Icons.flight_outlined, Colors.lightBlue),
  TransactionCategory.education => (Icons.school_outlined, Colors.indigo),
  TransactionCategory.insurance => (Icons.shield_outlined, Colors.cyan),
  TransactionCategory.investments => (Icons.trending_up_rounded, Colors.lime),
  TransactionCategory.salary => (
    Icons.account_balance_wallet_outlined,
    Colors.green,
  ),
  TransactionCategory.refunds => (Icons.undo_rounded, Colors.teal),
  TransactionCategory.others => (Icons.category_outlined, Colors.blueGrey),
};
