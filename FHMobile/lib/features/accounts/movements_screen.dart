import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/paged_list.dart';
import '../../core/ui/style.dart';
import '../debts/linked_records.dart';
import '../form_widgets.dart';
import '../operations/preview.dart';

class MovementsScreen extends StatefulWidget {
  const MovementsScreen(this.api, this.account, this.calendar, {super.key});
  final FinanceApi api;
  final Account account;
  final BusinessCalendar calendar;
  @override
  State<MovementsScreen> createState() => _MovementsState();
}

class _MovementsState extends State<MovementsScreen> {
  int version = 0;
  String? notice;

  Future<void> open(AccountMovement m) async {
    if (m.debtId != null) {
      final result = await Navigator.push<ReviewResult>(
        context,
        MaterialPageRoute(
          builder: (_) =>
              LinkedRecords(widget.api, widget.calendar, m.debtId!, m.sourceId),
        ),
      );
      if (mounted && result != null) {
        setState(() {
          version++;
          notice = result == ReviewResult.saved
              ? 'Движения обновлены.'
              : 'Сверьте изменения с историей долга.';
        });
      }
      return;
    }
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => _RevisionList(widget.api, m.sourceId)),
    );
  }

  String label(AccountMovement m) {
    final type = switch (m.sourceKind) {
      'debt.payment' => 'Платёж по долгу',
      'debt.refund' => 'Возврат покупки по кредитке',
      _ => operationLabel(m.kind),
    };
    return m.reversal
        ? 'Сторно · $type'
        : m.replacement
        ? 'Замена · $type'
        : type;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Движения по счёту')),
    body: Body(
      children: [
        Text(widget.account.name, style: section),
        smallGap,
        const Text(
          'Здесь видны полные суммы платежей, в том числе погашение основного долга, отмены и замены.',
          style: hint,
        ),
        if (notice != null) ...[gap, Text(notice!, style: hint)],
        gap,
        PagedList<AccountMovement>(
          key: ValueKey(version),
          fetch: (cursor) => widget.api.movements(widget.account.id, cursor),
          empty: const Text('Движений пока нет.', style: hint),
          item: (m) => Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              child: ListTile(
                onTap: () => open(m),
                title: Text(label(m)),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(localDay(m.date), style: hint),
                    smallGap,
                    Text(
                      signedAmount(m.amount),
                      style: section.copyWith(
                        color: m.amount.startsWith('-') ? ink : pine,
                      ),
                    ),
                  ],
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

class _RevisionList extends StatefulWidget {
  const _RevisionList(this.api, this.id);
  final FinanceApi api;
  final String id;
  @override
  State<_RevisionList> createState() => _RevisionState();
}

class _RevisionState extends State<_RevisionList> {
  late var data = widget.api.accountChoices();
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('История изменений')),
    body: LoadedBody(
      data,
      () => setState(() => data = widget.api.accountChoices()),
      (list) => Body(
        children: [
          PagedList<OperationRevision>(
            fetch: (cursor) => widget.api.revisions(widget.id, cursor),
            empty: const Text('Нет изменений.'),
            item: (r) => Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Panel(
                children: [
                  Text(
                    'Версия ${r.after.revision} · ${r.label}',
                    style: section,
                  ),
                  gap,
                  Text(
                    operationSummary(r.after, {for (final a in list) a.id: a}),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
