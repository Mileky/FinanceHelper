import '../../core/network/debt_models.dart';
import '../../core/ui/money.dart';

BigInt scheduledDebt(List<Debt> debts, DateTime month) {
  var due = BigInt.zero;
  for (final debt in debts) {
    for (final row in debt.schedule.items) {
      if (row.unpaid &&
          row.due.year == month.year &&
          row.due.month == month.month) {
        due += kopecks(row.remaining);
      }
    }
  }
  return due;
}

BigInt? undatedDebt(String unpaid, BigInt dated) {
  final difference = kopecks(unpaid) - dated;
  return difference.isNegative ? null : difference;
}

String noDueDate(Debt debt) {
  final minimum = debt.terms['minimum_payment'] as String?;
  if (minimum == null || minimum == '0.00') {
    return 'Дата следующего платежа не задана';
  }
  return 'Минимум ${rub(minimum)} в месяц. Дата не задана';
}
