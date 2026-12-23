import '../../core/network/models.dart';
import '../../core/network/operation_input.dart';
import '../../core/ui/money.dart';

Map<String, String> projectedBalances(
  Map<String, Account> accounts,
  OperationInput input,
  Operation? previous,
) {
  return _balances(accounts, input, previous);
}

Map<String, String> reversedBalances(
  Map<String, Account> accounts,
  Operation original,
) => _balances(accounts, null, original);

Map<String, String> _balances(
  Map<String, Account> accounts,
  OperationInput? input,
  Operation? previous,
) {
  final adjustments = <String, BigInt>{};
  void add(String account, BigInt delta) {
    adjustments[account] = (adjustments[account] ?? BigInt.zero) + delta;
  }

  void apply(String kind, String account, String? target, BigInt amount) {
    add(account, kind == 'TRANSFER' || kind == 'EXPENSE' ? -amount : amount);
    if (target != null) add(target, amount);
  }

  if (previous != null) {
    apply(
      previous.kind,
      previous.accountId,
      previous.targetId,
      -kopecks(previous.amount),
    );
  }
  if (input != null) {
    apply(input.kind, input.accountId, input.targetId, kopecks(input.amount));
  }
  return {
    for (final entry in adjustments.entries)
      entry.key: fromKopecks(
        kopecks(accounts[entry.key]!.balance) + entry.value,
      ),
  };
}

String operationSummary(Operation op, Map<String, Account> accounts) {
  final parts = [
    '${op.label} · ${rub(op.amount)} · ${localDay(op.date)}',
    [op.accountId, ?op.targetId]
        .map(
          (id) =>
              accounts[id]?.name ??
              (op.debtId == id ? 'Кредитная карта' : 'Счёт $id'),
        )
        .join(' → '),
    for (final a in op.allocations)
      '${a.category.name} · ${rub(a.amount)}${op.kind == 'EXPENSE'
          ? a.necessary
                ? ' · обязательный'
                : ' · необязательный'
          : ''}${a.refunded != null && a.refunded != '0.00' ? ' · возвращено ${rub(a.refunded!)}' : ''}',
    if (op.merchant.isNotEmpty) op.merchant,
    if (op.mcc.isNotEmpty) 'MCC ${op.mcc}',
    if (op.note.isNotEmpty) op.note,
  ];
  return parts.join('\n');
}

String operationReview(
  OperationInput input,
  Map<String, Account> accounts,
  Operation? previous,
) {
  final balances = projectedBalances(accounts, input, previous);
  final lines = [
    if (previous != null)
      'Было\n${operationSummary(previous, accounts)}\n\nСтанет',
    '${operationLabel(input.kind)} · ${rub(input.amount)} · ${localDay(DateTime.parse(input.day))}',
    [
      input.accountId,
      ?input.targetId,
    ].map((id) => accounts[id]!.name).join(' → '),
    for (final a in input.allocations)
      if (input.kind != 'REFUND')
        '${a.category.name} · ${rub(a.amount)}${input.kind == 'EXPENSE'
            ? a.necessary
                  ? ' · обязательный'
                  : ' · необязательный'
            : ''}',
    if (input.merchant.isNotEmpty) input.merchant,
    if (input.mcc.isNotEmpty) 'MCC ${input.mcc}',
    if (input.note.isNotEmpty) input.note,
    '\nОжидаемые остатки',
    for (final row in balances.entries)
      '${accounts[row.key]!.name}\n${rub(accounts[row.key]!.balance)} → ${rub(row.value)}${row.value.startsWith('-') ? '\nОтрицательный остаток' : ''}',
    if (input.kind == 'TRANSFER') '\nПеревод не меняет доходы и расходы.',
  ];
  return lines.join('\n');
}
