import 'models.dart';

class Outlook {
  Outlook.fromJson(Json v)
    : basis = v['basis'] as String,
      method = v['method'] as String,
      asOf = v['as_of'] as String,
      generated = DateTime.parse(v['generated_at'] as String),
      stale = v['stale'] as bool,
      months = rows(v, 'months'),
      history = rows(v, 'history') {
    if (months.length != 2) throw const FormatException();
  }
  final String basis, method, asOf;
  final DateTime generated;
  final bool stale;
  final List<Json> months, history;
  bool get available => months.any((m) => hasIncome(m) || hasExpenses(m));
  static bool hasIncome(Json m) => m['income_source'] != 'INSUFFICIENT';
  static bool hasExpenses(Json m) => m['expense_source'] != 'INSUFFICIENT';

  static bool knownExpensesOnly(Json m) => m['expense_source'] == 'CALENDAR';
  static bool chargesOnly(Json m) =>
      knownExpensesOnly(m) &&
      m['actual_expenses'] == '0.00' &&
      m['charges'] != '0.00' &&
      m['expenses'] == m['charges'];

  Json proposal() => {
    'name': 'Расчёт по прогнозу · $asOf',
    'options': {
      'horizon': 3,
      'overrides': [
        for (final m in months)
          if (hasIncome(m) || hasExpenses(m))
            {
              'month': m['month'],
              if (hasIncome(m)) 'income': m['remaining_income'],
              if (hasExpenses(m)) ...{
                'essential': m['essential'],
                'discretionary': m['optional'],
              },
            },
      ],
    },
  };
}

class Advice {
  Advice.fromJson(Json j)
    : id = j['id'] as String,
      revision = j['revision'] as int,
      planId = j['plan_id'] as String,
      effectiveId = j['effective_plan_id'] as String?,
      basisId = j['basis_plan_id'] as String?,
      burden = j['debt_burden_change'] as Json?,
      proposalId = j['proposal_id'] as String?,
      month = j['month'] as String,
      reason = j['reason'] as String,
      action = j['action'] as String,
      metric = j['metric'] as String,
      kind = j['kind'] as String,
      status = j['status'] as String,
      subject = j['subject'] as String?,
      baseline = j['baseline'] as String,
      target = j['target'] as String,
      closingAfterPayment = j['closing_after_payment'] as String?,
      actual = j['actual'] as String,
      outcome = j['outcome'] as String?,
      created = DateTime.parse(j['created_at'] as String);
  final String id,
      planId,
      kind,
      reason,
      action,
      status,
      month,
      metric,
      baseline,
      target,
      actual;
  final DateTime created;
  final String? subject, proposalId, outcome, effectiveId, basisId;
  final String? closingAfterPayment;
  bool get extraPayment => actionable && action == 'INCREASE_EXTRA';
  bool get noSpareCash => extraPayment && closingAfterPayment == '0.00';
  final Json? burden;
  String get sourceId => effectiveId ?? planId;
  bool get loadChange => reason == 'DEBT_BURDEN_CHANGED';
  final int revision;
  bool get open => status == 'OPEN';
  bool get actionable => open && !loadChange && action != 'INFORM';
  Json get decision => {'expected_revision': revision, 'confirm': true};
}
