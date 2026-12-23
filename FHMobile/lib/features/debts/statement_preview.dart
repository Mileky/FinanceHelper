import 'package:material_ui/material_ui.dart';

import '../../core/network/api.dart';
import '../../core/network/debt_models.dart';
import '../../core/network/errors.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import 'debt_ui.dart';

class StatementPreviewScreen extends StatefulWidget {
  const StatementPreviewScreen(
    this.api,
    this.debt,
    this.draft,
    this.preview, {
    super.key,
  });
  final FinanceApi api;
  final Debt debt;
  final Json draft, preview;
  @override
  State<StatementPreviewScreen> createState() => _StatementPreviewState();
}

class _StatementPreviewState extends State<StatementPreviewScreen> {
  late Json preview = widget.preview;
  late Future<List<DebtFact>> data = load();
  Future<List<DebtFact>> load() async {
    final ids = notes(preview, 'candidates');
    if (ids.isEmpty) return [];
    final facts = await widget.api.debtFacts(widget.debt.id);
    final payments = facts
        .where((f) => f.activePayment && ids.contains(f.id))
        .toList();
    if (payments.length != ids.length) {
      throw const ApiError('FINANCE_CONFLICT', status: 409);
    }
    return payments;
  }

  List<String> get selected => notes(preview, 'matched_payment_ids');
  bool busy = false;
  String? error;

  Future<void> recalculate(List<String> ids) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      preview = await widget.api.previewStatement(widget.debt, {
        ...widget.draft,
        'payment_ids': ids,
      });
    } on ApiError catch (e) {
      error = e.message;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save(List<DebtFact> payments) async {
    final draft = {...widget.draft, 'payment_ids': selected.toList()};
    final result = await review(
      context,
      'Сохранить выписку?',
      [
        widget.debt.name,
        '${displayDate(draft['business_date'])} · ${draft['reference']}',
        if (draft['statement']['minimum_payment'] != null) ...[
          'Минимум  ${rub(draft['statement']['minimum_payment'])} до ${displayDate(draft['statement']['due_date'])}',
          for (final id in selected)
            'Платёж №${payments.firstWhere((f) => f.id == id).revision}',
          'Зачтено  ${rub(preview['applied'])}',
          'Осталось  ${rub(preview['remaining'])}',
        ],
        if (draft['statement']['grace_amount'] != null)
          'Для льготы  ${rub(draft['statement']['grace_amount'])} до ${displayDate(draft['statement']['grace_until'])}',
        'Календарь обновится. Повторного списания не будет.',
      ].join('\n'),
      'Сохранить',
      (key, _) =>
          widget.api.recordDebt(widget.debt, DebtAction.statement, draft, key),
    );
    if (mounted) finishReview(context, result);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Проверка выписки')),
    body: DebtBody(
      data,
      () => setState(() => data = load()),
      (payments) => Body(
        children: [
          Panel(
            children: [
              Text(widget.debt.name, style: section),
              smallGap,
              Text(
                '${displayDate(widget.draft['business_date'])} · ${widget.draft['reference']}',
                style: hint,
              ),
              ...statementMetrics(widget.draft['statement']),
            ],
          ),
          gap,
          if (payments.isNotEmpty) ...[
            const Text('Зачесть в минимум', style: section),
            smallGap,
            const Text(
              'Отметьте уже проведённые платежи в порядке зачёта. В минимум попадёт только нужная часть суммы.',
              style: hint,
            ),
            for (final f in payments)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: selected.contains(f.id),
                title: Text('${rub(f.amount)} · ${localDay(f.date)}'),
                subtitle: Text(
                  'Платёж №${f.revision}${selected.contains(f.id) ? ' · порядок ${selected.indexOf(f.id) + 1}' : ''}',
                ),
                onChanged:
                    busy ||
                        preview['remaining'] == '0.00' &&
                            !selected.contains(f.id)
                    ? null
                    : (v) => recalculate(
                        v!
                            ? [...selected, f.id]
                            : (selected.toList()..remove(f.id)),
                      ),
              ),
            TextButton(
              onPressed: busy ? null : () => recalculate([]),
              child: const Text('Не учитывать платежи'),
            ),
            if (preview['requires_selection'] == true)
              const Text(
                'Выберите платежи или явно откажитесь от зачёта.',
                style: hint,
              ),
            gap,
          ],
          if (widget.draft['statement']['minimum_payment'] != null)
            Panel(
              color: mist,
              children: [
                Metric('Зачтено', rub(preview['applied'])),
                Metric(
                  'Осталось к оплате',
                  rub(preview['remaining']),
                  color: pine,
                ),
              ],
            ),
          gap,
          const Text(
            'Сохранение льготного периода подтверждает кредитор.',
            style: hint,
          ),
          if (busy) const LinearProgressIndicator(),
          if (error != null) Notice(error!),
          gap,
          Primary(
            'Проверить и сохранить',
            busy || error != null || preview['requires_selection'] == true
                ? null
                : () => save(payments),
          ),
        ],
      ),
    ),
  );
}
