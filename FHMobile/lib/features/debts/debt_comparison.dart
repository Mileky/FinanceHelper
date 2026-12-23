import '../../core/network/debt_models.dart';
import '../../core/network/models.dart';
import '../../core/ui/money.dart';

const strategies = {
  'AVALANCHE': 'Лавина',
  'SNOWBALL': 'Снежный ком',
  'PERSONALIZED': 'Персональный',
};

enum ExtraMode {
  auto('Рассчитать доступную сумму'),
  fixed('Фиксированная сумма'),
  monthly('По месяцам'),
  none('Без досрочного погашения');

  const ExtraMode(this.label);
  final String label;

  static ExtraMode fromParameters(Json p) {
    if (p['extras'] != null) return monthly;
    if (p['extra'] == null) return auto;
    if (p['extra'] == '0.00' && p['redirect'] == false) return none;
    return fixed;
  }
}

String periodText(int n) {
  final last = n % 10;
  final teen = n % 100 >= 11 && n % 100 <= 14;
  final unit = teen
      ? 'месяцев'
      : last == 1
      ? 'месяц'
      : last >= 2 && last <= 4
      ? 'месяца'
      : 'месяцев';
  return '$n $unit';
}

String budgetAt(Json parameters, int index) =>
    (parameters['budgets'] as List?)?[index] as String? ??
    parameters['monthly_budget'] as String;

Json baselineInput(Json run) => {
  'debt_ids': [for (final d in rows(run, 'debts')) d['id']],
  'plan_id': ?run['plan_resource']?['plan_id'],
  'parameters': {
    if (run['plan_resource'] == null)
      ...(Map.of(run['assumptions'] as Json)..remove('extras'))
    else ...{
      'as_of': run['assumptions']['as_of'],
      'months': run['assumptions']['months'],
    },
    'extra': '0.00',
    'redirect': false,
  },
};

bool _same(Object? a, Object? b) {
  if (a is Map && b is Map) {
    return a.length == b.length &&
        a.keys.every((k) => b.containsKey(k) && _same(a[k], b[k]));
  }
  if (a is List && b is List) {
    return a.length == b.length &&
        a.asMap().entries.every((e) => _same(e.value, b[e.key]));
  }
  return a == b;
}

Map<String, Json> _byId(List<Json> items, String key) => {
  for (final item in items) item[key] as String: item,
};

bool sameBasis(Json run, Json other) {
  final debts = rows(run, 'debts');
  return debts.isNotEmpty &&
      run['calculator_version'] == other['calculator_version'] &&
      _same(run['plan_resource'], other['plan_resource']) &&
      _same(
        baselineInput(run)['parameters'],
        baselineInput(other)['parameters'],
      ) &&
      _same(_byId(debts, 'id'), _byId(rows(other, 'debts'), 'id'));
}

class Repayment {
  Repayment(this.data) : months = rows(data, 'months');
  final Json data;
  final List<Json> months;
  String get code => data['strategy'] as String;
  bool get feasible => data['feasible'] == true;
  String? get payoff => data['payoff_month'] as String?;
  List<String> get warnings => notes(data, 'warnings');
  List<String> get assumptions => notes(data, 'assumptions');
  BigInt get cost =>
      kopecks(data['total_interest'] as String) +
      kopecks(data['total_fees'] as String);
  Json? get deficit => months
      .where((m) => kopecks(m['shortfall'] as String) > BigInt.zero)
      .firstOrNull;
  Json? get firstExtra => months
      .where((m) => kopecks(m['extra'] as String) > BigInt.zero)
      .firstOrNull;
  bool get settled =>
      feasible &&
      payoff != null &&
      months.isNotEmpty &&
      months.last['month'] == payoff &&
      kopecks(data['remaining'] as String) == BigInt.zero;
  bool get comparable =>
      settled &&
      ![...warnings, ...assumptions].any(
        const {
          'UNKNOWN_RATE_EXCLUDED',
          'UNKNOWN_ALLOCATION',
          'UNKNOWN_MINIMUM',
          'INSUFFICIENT_FOR_MINIMUM',
        }.contains,
      );

  bool sameDistribution(Repayment other) {
    if (months.isEmpty ||
        months.length != other.months.length ||
        feasible != other.feasible ||
        payoff != other.payoff ||
        cost != other.cost ||
        data['total_paid'] != other.data['total_paid']) {
      return false;
    }
    for (final (i, m) in months.indexed) {
      final n = other.months[i];
      final payments = rows(m, 'payments');
      if (payments.isEmpty ||
          m['month'] != n['month'] ||
          m['minimum'] != n['minimum'] ||
          m['extra'] != n['extra'] ||
          m['shortfall'] != n['shortfall'] ||
          !_same(
            _byId(payments, 'debt_id'),
            _byId(rows(n, 'payments'), 'debt_id'),
          )) {
        return false;
      }
    }
    return true;
  }
}

List<Repayment> optionsOf(Json run) =>
    rows(run, 'results').map(Repayment.new).toList();

class DebtComparison {
  DebtComparison(this.run, this.baseline) : options = optionsOf(run);
  final Json run;
  final Repayment? baseline;
  final List<Repayment> options;

  Iterable<Repayment> get completed =>
      [...options, ?baseline].where((r) => r.comparable);
  bool lowest(Repayment item) =>
      item.comparable &&
      completed.length > 1 &&
      completed.every((r) => item.cost <= r.cost);
  bool fastest(Repayment item) =>
      item.comparable &&
      completed.length > 1 &&
      completed.every((r) => item.payoff!.compareTo(r.payoff!) <= 0);

  ({BigInt saved, int months})? difference(Repayment item) {
    final base = baseline;
    if (base == null || item == base || !base.comparable || !item.comparable) {
      return null;
    }
    int monthIndex(String period) {
      final date = DateTime.parse('$period-01');
      return date.year * 12 + date.month;
    }

    return (
      saved: base.cost - item.cost,
      months: monthIndex(base.payoff!) - monthIndex(item.payoff!),
    );
  }

  String? get explanation {
    if (options.length < 2 ||
        !options.first.feasible ||
        !options.skip(1).every(options.first.sameDistribution)) {
      return null;
    }
    final p = run['assumptions'] as Json;
    if (ExtraMode.fromParameters(p) == ExtraMode.none) {
      return 'Все платежи выполняются по текущему графику. Включите досрочное погашение для сравнения стратегий.';
    }
    if (rows(run, 'debts').length == 1) {
      return 'У вас выбран один долг. Стратегии различаются порядком погашения нескольких долгов, поэтому результаты могут совпадать.';
    }
    if (options.first.months.every(
      (m) =>
          kopecks(m['available'] as String) <= kopecks(m['minimum'] as String),
    )) {
      return 'Весь доступный бюджет используется для обязательных платежей. Свободных средств для досрочного погашения нет.';
    }
    if (options.first.firstExtra == null) {
      return 'За выбранный период доплаты не распределены. Проверьте режим доплаты и ограничения по долгам.';
    }
    return 'При заданных условиях стратегии приводят к одинаковому распределению платежей.';
  }
}
