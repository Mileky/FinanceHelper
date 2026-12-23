import '../ui/money.dart';
import 'budget_models.dart';
import 'models.dart';

DateTime addMonths(DateTime d, int count) => DateTime(d.year, d.month + count);

typedef ReportAccount = ({String id, String label});

class ReportQuery {
  const ReportQuery(
    this.from,
    this.to, {
    this.account,
    this.category,
    this.necessary,
  });
  final DateTime from, to;
  final ReportAccount? account;
  final Category? category;
  final bool? necessary;
  int get length => (to.year - from.year) * 12 + to.month - from.month + 1;
  bool get valid =>
      from.year >= 1 && to.year <= 9999 && length >= 1 && length <= 120;
  bool get filtered => account != null || category != null || necessary != null;
  Map<String, String> get parameters => {
    'from': monthKey(from),
    'to': monthKey(to),
    'account_id': ?account?.id,
    'necessity': ?necessary?.toString(),
    if (category != null)
      if (category!.userId == null)
        'system_code': category!.code
      else
        'user_category_id': category!.id,
  };
  ReportQuery range(DateTime start, DateTime end) => ReportQuery(
    start,
    end,
    account: account,
    category: category,
    necessary: necessary,
  );
}

class Freshness {
  Freshness.fromJson(Json json)
    : source = json['source'] as String,
      version = json['source_version'] as int,
      projection = json['projection_version'] as int,
      status = json['status'] as String,
      stale = json['stale'] as bool,
      asOf = DateTime.parse(json['as_of'] as String).toLocal(),
      updated = json['updated_at'] == null
          ? null
          : DateTime.parse(json['updated_at'] as String).toLocal();
  final String source, status;
  final int version, projection;
  final bool stale;
  final DateTime asOf;
  final DateTime? updated;
}

class ReportMonth {
  ReportMonth.fromJson(Json json)
    : period = json['period'] as String,
      actual = Actuals.fromJson(json['actual'] as Json),
      freshness = Freshness.fromJson(json['freshness'] as Json);
  final String period;
  final Actuals actual;
  final Freshness freshness;
  DateTime get date => DateTime.parse('$period-01');
}

enum Figure {
  income('income'),
  expenses('expenses'),
  refunds('refunds'),
  consumption('consumption'),
  necessary('necessary'),
  optional('optional'),
  net('net'),
  cashIn('cash_in'),
  cashOut('cash_out'),
  cashFlow('cash_flow'),
  transferIn('transfer_in'),
  transferOut('transfer_out'),
  creditPurchases('credit_purchases'),
  creditRefunds('credit_refunds'),
  debtPayments('debt_payments'),
  principal('principal'),
  interest('interest'),
  fees('fees'),
  penalties('penalties');

  const Figure(this.key);
  final String key;
}

BigInt _amount(Json json, String key) {
  final value = json[key] as String;
  if (!RegExp(r'^-?\d+\.\d{2}$').hasMatch(value)) throw const FormatException();
  return kopecks(value);
}

class Actuals {
  Actuals.fromJson(Json json)
    : _values = {for (final f in Figure.values) f: _amount(json, f.key)},
      categories = (json['categories'] as List)
          .cast<Json>()
          .map(Spending.fromJson)
          .toList();

  Actuals.sum(Iterable<Actuals> items) {
    final grouped = <(String, String?), Spending>{};
    _values = {for (final f in Figure.values) f: BigInt.zero};
    for (final item in items) {
      for (final f in Figure.values) {
        _values[f] = this[f] + item[f];
      }
      for (final row in item.categories) {
        final key = (row.code, row.id);
        grouped[key] = row.plus(grouped[key]);
      }
    }
    categories = grouped.values.toList()
      ..sort((a, b) => b.amount.compareTo(a.amount));
  }
  late final Map<Figure, BigInt> _values;
  late final List<Spending> categories;
  BigInt operator [](Figure f) => _values[f]!;
  bool get empty => _values.values.every((v) => v == BigInt.zero);
}

class Spending {
  Spending(
    this.code,
    this.id,
    this.label,
    this.amount,
    this.necessary,
    this.optional,
  );
  Spending.fromJson(Json json)
    : this(
        json['system_code'] as String,
        json['user_category_id'] as String?,
        json['label'] as String,
        _amount(json, 'amount'),
        _amount(json, 'necessary'),
        _amount(json, 'optional'),
      );
  final String code, label;
  final String? id;
  final BigInt amount, necessary, optional;

  Spending plus(Spending? earlier) => earlier == null
      ? this
      : Spending(
          code,
          id,
          label,
          amount + earlier.amount,
          necessary + earlier.necessary,
          optional + earlier.optional,
        );

  String? share(BigInt total) => percentageOf(amount, total);
}

class Movements {
  Movements.fromJson(Json json)
    : inflow = json['inflow'] as String,
      outflow = json['outflow'] as String,
      debt = json['debt_payments'] as String,
      net = json['net'] as String;
  final String inflow, outflow, debt, net;
}

class MonthlyOverview {
  MonthlyOverview.fromJson(Json json)
    : month = ReportMonth.fromJson(json['month'] as Json) {
    final k = json['kpis'] as Json, flow = k['cash_flow'] as Json;
    asOf = DateTime.parse(k['as_of'] as String);
    warnings = (k['warnings'] as List).cast<String>().toList();
    position = k['position'] as Json;
    actual = Movements.fromJson(flow['actual'] as Json);
    remaining = Movements.fromJson(flow['scheduled_remaining'] as Json);
    plan = flow['plan_remaining'] == null
        ? null
        : Movements.fromJson(flow['plan_remaining'] as Json);
    burden = k['debt_burden'] as Json;
    coverage = k['coverage'] as Json;
    budget = BudgetProgress.fromJson(k['budget']['total'] as Json);
    excess = k['budget']['excess'] as String;
    budgetRevision = k['budget']['approved_revision'] as int?;
    goals = (k['goals'] as List).cast<Json>().toList();
    risk = k['deficit_risk'] as Json;
    forecast = json['forecast'] as Json;
  }
  final ReportMonth month;
  late final DateTime asOf;
  late final List<String> warnings;
  late final Json position, burden, coverage, risk, forecast;
  late final Movements actual, remaining;
  late final Movements? plan;
  late final BudgetProgress budget;
  late final String excess;
  late final int? budgetRevision;
  late final List<Json> goals;
}
