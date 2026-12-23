import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/money.dart';
import '../../core/ui/paged_list.dart';
import '../../core/ui/style.dart';
import 'preview.dart';
import 'refund_screen.dart';

class PurchaseActions extends StatelessWidget {
  const PurchaseActions(
    this.api,
    this.purchase,
    this.accounts,
    this.calendar,
    this.openRefund, {
    super.key,
  });
  final FinanceApi api;
  final Operation purchase;
  final Map<String, Account> accounts;
  final BusinessCalendar calendar;
  final ValueChanged<Operation> openRefund;

  Future<void> start(BuildContext context) async {
    final active = accounts.values
        .where((a) => !a.archived && !a.openingDate.isAfter(calendar.today))
        .toList();
    if (active.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Для возврата нужен активный счёт.')),
      );
      return;
    }
    final result = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => RefundScreen(api, purchase, active, calendar),
      ),
    );
    if (context.mounted && result != null) Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) {
    final left = refundable(purchase);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (purchase.hasRefunds) ...[
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Связанные возвраты'),
            children: [
              PagedList<Operation>(
                fetch: (cursor) =>
                    api.operations(purchaseId: purchase.id, cursor: cursor),
                item: (op) => ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('${rub(op.amount)} · ${localDay(op.date)}'),
                  subtitle: Text(
                    accounts[op.accountId]?.name ?? 'Счёт зачисления',
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => openRefund(op),
                ),
                empty: const Text(
                  'Нет действующих возвратов. Обновите покупку.',
                ),
              ),
            ],
          ),
          Text(
            left == BigInt.zero
                ? 'Покупка полностью возвращена'
                : 'Можно вернуть ещё ${rub(fromKopecks(left))}',
            style: const TextStyle(color: pine, fontWeight: FontWeight.w700),
          ),
        ],
        if (left > BigInt.zero)
          OutlinedButton.icon(
            onPressed: () => start(context),
            icon: const Icon(Icons.undo_rounded),
            label: const Text('Оформить возврат'),
          ),
      ],
    );
  }
}

class DeleteOperation extends StatelessWidget {
  const DeleteOperation(
    this.api,
    this.operation,
    this.accounts,
    this.onConflict, {
    super.key,
  });
  final FinanceApi api;
  final Operation operation;
  final Map<String, Account> accounts;
  final VoidCallback onConflict;

  Future<void> remove(BuildContext context) async {
    final refund = operation.kind == 'REFUND';
    String describe(Map<String, Account> accounts) {
      final balances = reversedBalances(accounts, operation);
      return [
        if (refund)
          'Сумма ${accounts[operation.accountId]?.kind == AccountKind.debit ? "на карте" : "на счёте"} уменьшится на ${rub(operation.amount)}.\n',
        operationSummary(operation, accounts),
        '\nОжидаемые остатки',
        for (final entry in balances.entries)
          '${accounts[entry.key]!.name}\n${rub(accounts[entry.key]!.balance)} → ${rub(entry.value)}${entry.value.startsWith('-') ? '\nОтрицательный остаток' : ''}',
        if (operation.occurrenceId != null)
          '\nСвязь с календарём будет снята. Сумма к оплате пересчитается.',
        if (refund)
          '\nСумма снова станет доступна для возврата по этой покупке.',
        '\nЗапись исчезнет из списка и текущих расчётов. Журнал изменений сохранится.',
      ].join('\n');
    }

    final result = await review(
      context,
      refund ? 'Отменить возврат?' : 'Удалить операцию?',
      describe(accounts),
      refund ? 'Отменить возврат' : 'Удалить',
      (key, token) => api.deleteOperation(operation, key, token),
      accounts: {for (final a in accounts.values) a.id: a.name},
      cash: CashContext(api, describe),
      cancelLabel: refund ? 'Оставить возврат' : 'Отмена',
      destructive: true,
    );
    if (!context.mounted || result == ReviewResult.cancelled) return;
    if (result == ReviewResult.conflict) return onConflict();
    Navigator.pop(
      context,
      result == ReviewResult.saved
          ? (refund ? 'Возврат отменён' : 'Операция удалена')
          : 'Проверьте историю перед повторной отменой.',
    );
  }

  @override
  Widget build(BuildContext context) {
    if (operation.source == 'DEBT') return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: operation.hasRefunds
          ? const Text(
              'Чтобы удалить покупку, сначала отмените все связанные возвраты.',
              style: TextStyle(color: muted),
            )
          : accounts[operation.accountId]?.archived == true ||
                accounts[operation.targetId]?.archived == true
          ? const Text(
              'Удаление затронет архивный счёт и недоступно.',
              style: TextStyle(color: muted),
            )
          : TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: danger),
              onPressed: () => remove(context),
              icon: const Icon(Icons.delete_outline),
              label: Text(
                operation.kind == 'REFUND'
                    ? 'Отменить возврат'
                    : 'Удалить операцию',
              ),
            ),
    );
  }
}
