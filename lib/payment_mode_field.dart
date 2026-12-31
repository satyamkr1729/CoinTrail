import 'package:material_ui/material_ui.dart';

import 'payment_mode.dart';

class PaymentModeField extends StatelessWidget {
  const PaymentModeField({
    required this.mode,
    required this.onChanged,
    this.compact = false,
    this.pill = false,
    super.key,
  });

  final PaymentMode mode;
  final ValueChanged<PaymentMode?>? onChanged;
  final bool compact;
  final bool pill;

  @override
  Widget build(BuildContext context) => DropdownButtonFormField<PaymentMode>(
    initialValue: mode,
    isExpanded: true,
    decoration: InputDecoration(
      labelText: 'Payment mode',
      border: pill
          ? const OutlineInputBorder(
              borderRadius: BorderRadius.all(Radius.circular(999)),
            )
          : null,
      floatingLabelAlignment: pill ? FloatingLabelAlignment.center : null,
      prefixIcon: Icon(paymentModeIcon(mode), size: 20),
      prefixIconConstraints: compact
          ? const BoxConstraints(minWidth: 36, minHeight: 48)
          : null,
      contentPadding: compact
          ? const EdgeInsetsDirectional.fromSTEB(8, 12, 8, 12)
          : null,
    ),
    items: [
      for (final option in PaymentMode.values)
        DropdownMenuItem(
          value: option,
          child: Row(
            children: [
              Icon(paymentModeIcon(option), size: 20),
              const SizedBox(width: 8),
              Flexible(child: Text(option.label)),
            ],
          ),
        ),
    ],
    selectedItemBuilder: (_) => [
      for (final option in PaymentMode.values)
        Text(option.label, overflow: TextOverflow.ellipsis),
    ],
    onChanged: onChanged,
  );
}

IconData paymentModeIcon(PaymentMode mode) => switch (mode) {
  PaymentMode.upi => Icons.qr_code_scanner,
  PaymentMode.upiRupay => Icons.contactless_outlined,
  PaymentMode.creditCard => Icons.credit_card_outlined,
  PaymentMode.debitCard => Icons.payment_outlined,
  PaymentMode.netBanking => Icons.account_balance_outlined,
  PaymentMode.cash => Icons.payments_outlined,
  PaymentMode.wallet => Icons.account_balance_wallet_outlined,
  PaymentMode.others => Icons.more_horiz,
};
