import 'package:material_ui/material_ui.dart';

import '../../core/network/models.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';

class OperationTile extends StatelessWidget {
  const OperationTile(
    this.operation, {
    this.accountId,
    this.accounts,
    required this.onTap,
    super.key,
  });
  final Operation operation;
  final String? accountId;
  final Map<String, Account>? accounts;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final op = operation;
    final transfer = op.kind == 'TRANSFER';
    final incoming =
        op.kind == 'INCOME' ||
        op.kind == 'REFUND' ||
        (transfer && accountId == op.targetId);
    final sign = op.kind == 'ADJUSTMENT' || (transfer && accountId == null)
        ? ''
        : incoming
        ? '+'
        : '−';
    final text = op.note.isNotEmpty ? op.note : op.merchant;
    final route = [op.accountId, ?op.targetId]
        .map(
          (id) =>
              accounts?[id]?.name ??
              (op.debtId == id ? 'Кредитная карта' : 'Счёт'),
        )
        .join(' → ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        child: ListTile(
          onTap: onTap,
          title: Text(
            '${op.label} · ${localDay(op.date)}',
            style: const TextStyle(color: muted, fontSize: 14),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (accounts != null)
                Text(
                  route,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: ink,
                  ),
                ),
              if (op.allocations.isNotEmpty)
                Text(op.allocations.map((p) => p.category.name).join(' · ')),
              if (op.debtId != null && op.debtId != op.accountId)
                Text(
                  op.kind == 'REFUND'
                      ? 'Возврат по кредитной карте'
                      : 'Начисления по долгу',
                  style: const TextStyle(color: muted, fontSize: 13),
                ),
              if (op.source == 'IMPORT')
                const Text(
                  'Из выписки',
                  style: TextStyle(color: muted, fontSize: 13),
                ),
              if (op.occurrenceId != null)
                const Text(
                  'Связано с календарём',
                  style: TextStyle(color: pine, fontSize: 13),
                ),
              if (text.isNotEmpty)
                Text(text, maxLines: 2, overflow: TextOverflow.ellipsis),
              Text(
                '$sign${rub(op.amount)}',
                style: section.copyWith(color: incoming ? pine : ink),
              ),
            ],
          ),
          trailing: onTap == null
              ? null
              : const Icon(Icons.chevron_right_rounded),
        ),
      ),
    );
  }
}
