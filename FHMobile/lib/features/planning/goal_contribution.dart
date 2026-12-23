import '../../core/network/calendar_models.dart';
import 'planning_ui.dart';

BigInt _min(BigInt left, BigInt right) => left < right ? left : right;

class GoalContribution {
  GoalContribution(
    this.goal,
    this.forecast,
    this.event,
    List<Account> accounts,
    DateTime today,
  ) {
    final available = forecast['monthly_available'] as String?;
    final effective =
        kopecks(forecast['target_amount']) - kopecks(goal.allocated);
    final requested = event == null
        ? available
        : event!.pending
        ? event!.remaining
        : '0.00';
    var amount = _min(kopecks(goal.missing), effective);
    amount = _min(amount, kopecks(requested ?? '0.00'));
    amount = _min(amount, kopecks(available ?? '0.00'));
    if (!goal.active ||
        const {'FUNDED', 'NO_CAPACITY'}.contains(forecast['status'])) {
      amount = BigInt.zero;
    }
    limit = amount > BigInt.zero ? amount : BigInt.zero;
    choices = accounts
        .where(
          (a) =>
              !a.archived &&
              !a.openingDate.isAfter(today) &&
              kopecks(a.available) > BigInt.zero,
        )
        .toList();
    choices.sort((a, b) {
      final coverage = increment(b).compareTo(increment(a));
      if (coverage != 0) return coverage;
      final linkedA = goal.forAccount(a.id)?.amount ?? '0.00';
      final linkedB = goal.forAccount(b.id)?.amount ?? '0.00';
      final linked = kopecks(linkedB).compareTo(kopecks(linkedA));
      return linked != 0 ? linked : a.name.compareTo(b.name);
    });
  }

  final Goal goal;
  final Json forecast;
  final Occurrence? event;
  late final BigInt limit;
  late final List<Account> choices;
  BigInt increment(Account account) => _min(limit, kopecks(account.available));
  BigInt current(Account account) =>
      kopecks(goal.forAccount(account.id)?.amount ?? '0.00');
  String total(Account account) =>
      fromKopecks(current(account) + increment(account));
}

void setMonthlyContribution(
  Map<String, Json> overrides,
  Iterable<String> months,
  String id,
  String? amount,
) {
  for (final month in months) {
    final values = <String, dynamic>{...?overrides[month]};
    final goals = [
      ...rows(values, 'goals').where((g) => g['goal_id'] != id),
      if (amount != null) <String, dynamic>{'goal_id': id, 'amount': amount},
    ];
    if (goals.isEmpty) {
      values.remove('goals');
    } else {
      values['goals'] = goals;
    }
    if (values.isEmpty) {
      overrides.remove(month);
    } else {
      overrides[month] = values;
    }
  }
}
