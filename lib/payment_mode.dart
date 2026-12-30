enum PaymentMode {
  upi('upi', 'UPI'),
  upiRupay('upi_rupay', 'UPI RuPay'),
  creditCard('credit_card', 'Credit card'),
  debitCard('debit_card', 'Debit card'),
  netBanking('net_banking', 'NetBanking'),
  cash('cash', 'Cash'),
  wallet('wallet', 'Wallet'),
  others('others', 'Others');

  const PaymentMode(this.id, this.label);

  final String id;
  final String label;

  static PaymentMode fromId(String? id) =>
      values.firstWhere((mode) => mode.id == id, orElse: () => others);
}
