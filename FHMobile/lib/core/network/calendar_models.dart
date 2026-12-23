import 'models.dart';

String? _categoryId(Json? ref) =>
    (ref?['user_category_id'] ?? ref?['system_code']) as String?;

class Recurrence {
  Recurrence.fromJson(Json json)
    : id = json['id'] as String,
      revision = json['revision'] as int,
      name = json['name'] as String,
      status = json['status'] as String,
      effective = DateTime.parse(json['effective_from'] as String),
      direction = json['direction'] as String,
      estimated = json['amount_mode'] == 'ESTIMATED',
      amount = json['amount'] as String,
      frequency = json['frequency'] as String,
      interval = json['interval'] as int,
      start = DateTime.parse(json['start_date'] as String),
      end = json['end_date'] == null
          ? null
          : DateTime.parse(json['end_date'] as String),
      zone = json['timezone'] as String,
      accountId = json['account_id'] as String,
      categoryId = _categoryId(json['category'] as Json)!;
  final String id,
      name,
      status,
      direction,
      amount,
      frequency,
      zone,
      accountId,
      categoryId;
  final int revision, interval;
  final bool estimated;
  final DateTime start, effective;
  final DateTime? end;
}

enum RuleAction { pause, resume, cancel }

class RecurrenceInput {
  const RecurrenceInput({
    required this.name,
    required this.amount,
    required this.estimated,
    required this.category,
    required this.accountId,
    required this.frequency,
    required this.interval,
    required this.start,
    this.end,
    required this.zone,
  });
  final String name, amount, accountId, frequency, start, zone;
  final String? end;
  final Category category;
  final int interval;
  final bool estimated;

  Json toJson() => {
    'name': name,
    'direction': category.kind,
    'account_id': accountId,
    'amount_mode': estimated ? 'ESTIMATED' : 'FIXED',
    'amount': amount,
    'category': category.reference,
    'frequency': frequency,
    'interval': interval,
    'start_date': start,
    'end_date': ?end,
    'timezone': zone,
  };
}

typedef CalendarSource = ({String id, String name});
typedef PaymentLink = ({String id, String amount});

class Occurrence {
  Occurrence.fromJson(Json json)
    : id = json['id'] as String,
      revision = json['revision'] as int,
      name = json['name'] as String,
      kind = json['kind'] as String,
      direction = json['direction'] as String,
      zone = json['timezone'] as String,
      due = DateTime.parse(json['due_date'] as String),
      planned = json['planned_amount'] as String,
      paid = json['paid_amount'] as String,
      remaining = json['remaining_amount'] as String,
      estimated = json['amount_mode'] == 'ESTIMATED',
      status = json['status'] as String,
      accountId = json['account_id'] as String?,
      categoryId = _categoryId(json['category'] as Json?),
      recurrenceId = json['recurrence_id'] as String?,
      goalId = json['goal_id'] as String?,
      debtId = json['debt_id'] as String?,
      installmentId = json['debt_installment_id'] as String?,
      matches = [
        for (final entry in (json['matches'] as List).cast<Json>())
          (
            id: entry['operation_id'] as String,
            amount: entry['amount'] as String,
          ),
      ];

  final String id,
      name,
      kind,
      direction,
      zone,
      planned,
      paid,
      remaining,
      status;
  final String? accountId,
      categoryId,
      recurrenceId,
      goalId,
      debtId,
      installmentId;
  final DateTime due;
  final int revision;
  final bool estimated;
  final List<PaymentLink> matches;
  bool get income => direction == 'INCOME';
  bool get pending =>
      const {'UPCOMING', 'PARTIALLY_PAID', 'OVERDUE'}.contains(status);
  bool get canPay => kind == 'RECURRING' && pending;
  bool get canSkip => canPay && matches.isEmpty && paid == '0.00';
}

class CalendarFilters {
  const CalendarFilters({
    this.kind,
    this.status,
    this.direction,
    this.account,
    this.rule,
    this.debt,
    this.goal,
  });
  final String? kind, status, direction;
  final CalendarSource? account, rule, debt, goal;

  Map<String, String> get query => {
    'kind': ?kind,
    'status': ?status,
    'direction': ?direction,
    'account_id': ?account?.id,
    'recurrence_id': ?rule?.id,
    'debt_id': ?debt?.id,
    'goal_id': ?goal?.id,
  };
}

class CalendarCatalog {
  CalendarCatalog(List<Account> accounts, List<Category> categories)
    : accounts = {for (final a in accounts) a.id: a},
      categories = {for (final c in categories) c.id: c};

  final Map<String, Account> accounts;
  final Map<String, Category> categories;
  List<Account> active(DateTime today) => accounts.values
      .where((a) => !a.archived && !a.openingDate.isAfter(today))
      .toList();
  List<Category> choices(String direction) => categories.values
      .where((c) => !c.archived && c.kind == direction)
      .toList();
}
