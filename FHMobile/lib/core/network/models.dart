typedef Json = Map<String, dynamic>;

List<Json> rows(Json data, String key) =>
    (data[key] as List? ?? const []).cast<Json>();

class Page<T> {
  const Page(this.items, this.next);
  final List<T> items;
  final String? next;

  static Page<T> parse<T>(Json data, T Function(Json) decode) {
    final pagination = data['pagination'] as Json;
    return Page(
      (data['items'] as List).cast<Json>().map(decode).toList(),
      pagination['has_more'] as bool
          ? pagination['next_cursor'] as String
          : null,
    );
  }
}

class Tokens {
  Tokens.fromJson(Json json)
    : access = json['access_token'] as String,
      refresh = json['refresh_token'] as String;
  final String access;
  final String refresh;
}

class DeviceSession {
  DeviceSession.fromJson(Json json)
    : id = json['id'] as String,
      label = json['device_label'] as String,
      current = json['current'] as bool,
      created = DateTime.parse(json['created_at'] as String).toLocal();

  final String id, label;
  final bool current;
  final DateTime created;
}

enum AccountKind {
  debit('DEBIT', 'Дебетовый'),
  cash('CASH', 'Наличные'),
  savings('SAVINGS', 'Накопительный');

  const AccountKind(this.code, this.label);
  final String code, label;
}

class Account {
  Account.fromJson(Json json)
    : id = json['id'] as String,
      name = json['name'] as String,
      kind = AccountKind.values.byName((json['kind'] as String).toLowerCase()),
      openingDate = DateTime.parse(json['opening_date'] as String),
      openingBalance = json['opening_balance'] as String,
      balance = json['balance'] as String,
      reserved = json['reserved'] as String,
      available = json['available'] as String,
      negative = json['negative'] as bool,
      archived = json['archived'] as bool,
      revision = json['revision'] as int;

  final String id, name, balance, reserved, available, openingBalance;
  final DateTime openingDate;
  final AccountKind kind;
  final bool negative, archived;
  final int revision;
}

class AccountMovement {
  AccountMovement.fromJson(Json j)
    : sourceId = j['source_id'] as String,
      sourceKind = j['source_kind'] as String,
      debtId = j['debt_id'] as String?,
      kind = j['kind'] as String,
      amount = j['amount'] as String,
      date = DateTime.parse(j['business_date'] as String),
      reversal = j['reverses_transaction_id'] != null,
      replacement = j['replaces_transaction_id'] != null;
  final String sourceKind, sourceId, kind, amount;
  final String? debtId;
  final DateTime date;
  final bool reversal, replacement;
}

class Reconciliation {
  Reconciliation.fromJson(Json json)
    : account = Account.fromJson(json['account'] as Json),
      delta = json['delta'] as String,
      operationId = json['operation_id'] as String?;

  final Account account;
  final String delta;
  final String? operationId;
}

class Category {
  Category.fromJson(Json json)
    : revision = json['revision'] as int?,
      archived = json['archived'] as bool? ?? false,
      code = (json['code'] ?? json['system_code']) as String,
      userId = json['id'] as String?,
      kind = json['kind'] as String,
      name = json['name'] as String,
      necessary = json['default_necessity'] as bool;

  Category.snapshot(Json json, this.kind)
    : revision = null,
      archived = false,
      code = json['system_code'] as String,
      userId = json['user_category_id'] as String?,
      name = json['label'] as String,
      necessary = json['default_necessity'] as bool;

  final int? revision;
  final bool archived;
  final String code, kind, name;
  final String? userId;
  final bool necessary;

  String get id => userId ?? code;
  Json get reference =>
      userId == null ? {'system_code': code} : {'user_category_id': userId};
}

class Allocation {
  const Allocation(
    this.category,
    this.amount,
    this.necessary, {
    this.refunded,
    this.id,
  });
  Allocation.fromJson(Json data, String kind)
    : id = data['id'] as String?,
      category = Category.snapshot(data['category'] as Json, kind),
      amount = data['amount'] as String,
      necessary = data['necessity'] as bool,
      refunded = data['refunded'] as String?;

  final Category category;
  final String amount;
  final bool necessary;
  final String? id, refunded;
  Json toJson() => {
    'category': category.reference,
    'amount': amount,
    'necessity': necessary,
  };
}

class Operation {
  Operation.fromJson(Json json)
    : id = json['id'] as String,
      kind = json['kind'] as String,
      accountId = json['account_id'] as String,
      debtId = json['debt_id'] as String?,
      occurrenceId = json['occurrence_id'] as String?,
      purchaseId = json['purchase_id'] as String?,
      targetId = json['target_account_id'] as String?,
      amount = json['amount'] as String,
      revision = json['revision'] as int,
      source = json['source'] as String,
      note = json['description'] as String? ?? '',
      merchant = json['merchant'] as String? ?? '',
      mcc = json['mcc'] as String? ?? '',
      date = DateTime.parse(json['business_date'] as String),
      balances = {
        for (final item in (json['balances'] as List? ?? const []).cast<Json>())
          item['account_id'] as String: item['balance'] as String,
      },
      allocations = (json['allocations'] as List)
          .cast<Json>()
          .map((a) => Allocation.fromJson(a, json['kind'] as String))
          .toList();

  final String id, kind, accountId, amount, source, note, merchant, mcc;
  final String? targetId, purchaseId, occurrenceId, debtId;
  final DateTime date;
  final int revision;
  final List<Allocation> allocations;
  final Map<String, String> balances;

  bool get editable => source != 'DEBT' && kind != 'ADJUSTMENT';
  bool get hasRefunds =>
      kind == 'EXPENSE' &&
      allocations.any((a) => (a.refunded ?? '0.00') != '0.00');

  String get label => operationLabel(kind);
}

String operationLabel(String kind) => switch (kind) {
  'INCOME' => 'Доход',
  'EXPENSE' => 'Расход',
  'TRANSFER' => 'Перевод',
  'REFUND' => 'Возврат',
  _ => 'Корректировка',
};

class OperationRevision {
  OperationRevision.fromJson(Json data)
    : before = data['before'] == null
          ? null
          : Operation.fromJson(data['before'] as Json),
      after = Operation.fromJson(data['after'] as Json),
      actor = data['actor_id'] as String,
      action = data['action'] as String,
      created = DateTime.parse(data['changed_at'] as String).toLocal();
  final Operation? before;
  final Operation after;
  final String actor, action;

  String get label => switch (action) {
    'CREATED' => 'Создание',
    'UPDATED' => 'Изменение',
    'DELETED' => 'Удаление',
    'REFUNDED' => 'Возврат',
    'RECONCILED' => 'Сверка',
    _ => 'Операция',
  };
  final DateTime created;
}

class Totals {
  Totals.fromJson(Json json)
    : income = json['income'] as String,
      expenses = json['net_expenses'] as String;
  final String income, expenses;
}
