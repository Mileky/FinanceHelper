import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/debt_models.dart';
import '../../core/network/errors.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/date_field.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/paged_list.dart';
import '../../core/ui/style.dart';
import '../calendar/calendar_ui.dart';
import 'debt_payment.dart';
import 'debt_ui.dart';

class ScheduleScreen extends StatelessWidget {
  const ScheduleScreen(this.api, this.calendar, this.debt, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  final Debt debt;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('График платежей')),
    body: Body(
      children: [
        Text(debt.name, style: title),
        gap,
        if (!debt.closed)
          OutlinedButton.icon(
            icon: const Icon(Icons.playlist_add),
            label: const Text('Ввести график кредитора'),
            onPressed: () async {
              final result = await openDebtPage<ReviewResult>(
                context,
                ScheduleEntry(api, debt),
              );
              if (context.mounted && result != null) {
                Navigator.pop(context, result);
              }
            },
          ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('История версий'),
          children: [
            PagedList<Schedule>(
              fetch: (cursor) => api.schedules(debt.id, cursor),
              empty: const Text('Нет версий'),
              item: (v) => ListTile(
                title: Text('Версия ${v.revision} · ${localDay(v.effective)}'),
                subtitle: Text(sourcesOfDebt[v.source] ?? v.source),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => openDebtPage<void>(
                  context,
                  Scaffold(
                    appBar: AppBar(title: Text('Версия ${v.revision}')),
                    body: Body(children: [ScheduleView(v)]),
                  ),
                ),
              ),
            ),
          ],
        ),
        gap,
        ScheduleView(
          debt.schedule,
          pay: debt.closed
              ? null
              : (row) async {
                  final result = await openDebtPage<ReviewResult>(
                    context,
                    DebtPaymentScreen(
                      api,
                      calendar,
                      debt.id,
                      installmentId: row.id,
                      remaining: row.remaining,
                    ),
                  );
                  if (context.mounted && result != null) {
                    Navigator.pop(context, result);
                  }
                },
        ),
      ],
    ),
  );
}

class ScheduleView extends StatefulWidget {
  const ScheduleView(this.schedule, {this.pay, super.key});
  final Schedule schedule;
  final ValueChanged<Installment>? pay;
  @override
  State<ScheduleView> createState() => _ScheduleViewState();
}

class _ScheduleViewState extends State<ScheduleView> {
  static const pageSize = 12;
  late int page = widget.schedule.items.indexWhere((v) => v.unpaid) ~/ pageSize;
  @override
  Widget build(BuildContext context) {
    final v = widget.schedule;
    final pay = widget.pay;
    final start = page * pageSize;
    final end = (start + pageSize).clamp(0, v.items.length);
    final t = v.terms;
    final rate = t['annual_rate'] as String?;
    final alternative = v.alternative;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Panel(
          children: [
            Text(sourcesOfDebt[v.source] ?? v.source, style: section),
            Text(
              'Версия ${v.revision} с ${localDay(v.effective)}',
              style: hint,
            ),
            if (v.reference != null)
              Text(
                [
                  v.reference!,
                  if (v.sourceDate != null) displayDate(v.sourceDate!),
                ].join(' · '),
              ),
            if (v.difference != null)
              Metric('Разница сумм', rub(v.difference!)),
            const Divider(),
            Metric('Расчёт', methods[t['method']] ?? 'Без расчёта'),
            Metric('Ставка', rate == null ? 'Нет данных' : '${ratePct(rate)}%'),
            if (t['day_count'] case final String basis)
              Metric('База дней', dayCountNames[basis] ?? 'Метод кредитора'),
            if (t['minimum_payment'] case final String min)
              Metric('Минимальный платёж', rub(min)),
            for (final change
                in (t['rate_changes'] as List? ?? const []).cast<Json>())
              Metric(
                'С ${displayDate(change['effective_from'] as String)}',
                '${ratePct(change['annual_rate'] as String)}%',
              ),
            ...calculationNotes(v.assumptions),
            if (alternative != null)
              ExpansionTile(
                title: const Text('Альтернативный расчёт'),
                tilePadding: EdgeInsets.zero,
                children: [
                  Metric('Всего', rub(alternative['total_amount'] as String)),
                  Metric(
                    'Проценты',
                    rub(alternative['total_interest'] as String),
                  ),
                  for (final row
                      in (alternative['installments'] as List? ?? const [])
                          .cast<Json>())
                    Metric(
                      displayDate(row['due_date'] as String),
                      rub(row['amount'] as String),
                    ),
                  ...calculationNotes(
                    notes(alternative, 'assumptions'),
                    showHelp: false,
                  ),
                ],
              ),
          ],
        ),
        gap,
        Text('Взносы · ${v.items.length}', style: section),
        if (v.items.isEmpty)
          const Text('Платежей по графику нет.', style: hint),
        if (v.items.length > pageSize)
          Row(
            children: [
              IconButton(
                tooltip: 'Предыдущие взносы',
                icon: const Icon(Icons.chevron_left_rounded),
                onPressed: page > 0 ? () => setState(() => page--) : null,
              ),
              Expanded(
                child: Text(
                  '${start + 1}–$end из ${v.items.length}',
                  textAlign: TextAlign.center,
                ),
              ),
              IconButton(
                tooltip: 'Следующие взносы',
                icon: const Icon(Icons.chevron_right_rounded),
                onPressed: end < v.items.length
                    ? () => setState(() => page++)
                    : null,
              ),
            ],
          ),
        for (final row in v.items.sublist(start, end)) ...[
          smallGap,
          Material(
            key: ValueKey(row.id),
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            child: ExpansionTile(
              shape: const Border(),
              collapsedShape: const Border(),
              title: Text(
                localDay(row.due),
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(rub(row.amount), style: section),
                  smallGap,
                  StateLabel(
                    row.status == 'DUE'
                        ? 'Сегодня'
                        : states[row.status] ?? row.status,
                    switch (row.status) {
                      'OVERDUE' => danger,
                      'PAID' => pine,
                      'PARTIALLY_PAID' => amberInk,
                      _ => blueInk,
                    },
                  ),
                  if (row.unpaid && row.paid != '0.00')
                    Text('Осталось  ${rub(row.remaining)}'),
                ],
              ),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Divider(),
                Text(sourcesOfDebt[row.source] ?? row.source, style: hint),
                if (row.split == null)
                  const Text('Разбивка неизвестна')
                else
                  for (final e in components.entries)
                    Metric(e.value, rub(row.split![e.key] as String)),
                if (row.balance != null)
                  Metric('Плановый остаток долга', rub(row.balance!)),
                const Divider(),
                Metric('Оплачено', rub(row.paid)),
                Metric('Осталось по взносу', rub(row.remaining), color: pine),
                if (row.unpaid && pay != null) ...[
                  smallGap,
                  Primary('Оплатить взнос', () => pay(row)),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _Line {
  _Line(this.date);
  DateTime date;
  final amount = TextEditingController();
  final split = SplitDraft();
  bool known = false;
  void dispose() {
    amount.dispose();
    split.dispose();
  }

  Json get draft => {
    'due_date': isoDay(date),
    'amount': decimal(amount.text),
    if (known) 'split': split.values,
  };
}

class ScheduleEntry extends StatefulWidget {
  const ScheduleEntry(this.api, this.debt, {super.key});
  final FinanceApi api;
  final Debt debt;
  @override
  State<ScheduleEntry> createState() => _ScheduleEntryState();
}

class _ScheduleEntryState extends State<ScheduleEntry> {
  final form = GlobalKey<FormState>();
  final reference = TextEditingController();
  late final today = debtDay(widget.debt);
  late DateTime from = later(widget.debt.schedule.effective, today),
      sourceDate = today;
  late final rows = [_Line(followingMonth(from))];
  bool verified = false, busy = false;
  String? error;

  @override
  void dispose() {
    reference.dispose();
    for (final row in rows) {
      row.dispose();
    }
    super.dispose();
  }

  Future<void> preview() async {
    if (busy || !form.currentState!.validate()) return;
    var prior = nextDay(from, -1);
    for (final row in rows) {
      if (!row.date.isAfter(prior)) {
        setState(
          () => error = 'Даты должны идти по возрастанию с даты применения.',
        );
        return;
      }
      if (row.known && !row.split.exact(decimal(row.amount.text)!)) {
        setState(
          () => error = 'Проверьте сумму частей за ${localDay(row.date)}.',
        );
        return;
      }
      prior = row.date;
    }
    final draft = <String, dynamic>{
      'reference': reference.text.trim(),
      'source_date': isoDay(sourceDate),
      'effective_from': isoDay(from),
      'source': verified ? 'VERIFIED_CREDITOR' : 'MANUAL',
      'items': rows.map((r) => r.draft).toList(),
    };
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final version = await widget.api.previewSchedule(widget.debt, draft);
      if (!mounted) return;
      final result = await openDebtPage<ReviewResult>(
        context,
        Scaffold(
          appBar: AppBar(title: const Text('Проверка графика')),
          body: Body(
            children: [
              ScheduleView(version),
              gap,
              Builder(
                builder: (ctx) => Primary('Применить график', () async {
                  final outcome = await review(
                    ctx,
                    'Сохранить график?',
                    '${widget.debt.name}\nВзносов в новой версии — ${version.items.length}.\nСохранённые оплаты останутся в истории.',
                    'Сохранить',
                    (key, _) async {
                      await widget.api.recordDebt(
                        widget.debt,
                        DebtAction.schedule,
                        {...draft, 'confirm': true},
                        key,
                      );
                    },
                  );
                  if (ctx.mounted) finishReview(ctx, outcome);
                }),
              ),
            ],
          ),
        ),
      );
      if (mounted && result != null) finishReview(context, result);
    } on ApiError catch (e) {
      if (!mounted) return;
      if (e.code == 'FINANCE_CONFLICT') {
        Navigator.pop(context, ReviewResult.conflict);
        return;
      }
      setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Новый график')),
    body: Body(
      children: [
        AbsorbPointer(
          absorbing: busy,
          child: Form(
            key: form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DebtText('Документ или источник', reference, max: 200),
                gap,
                const Label('Дата документа'),
                DateField(
                  sourceDate,
                  (v) => setState(() => sourceDate = v),
                  today: today,
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Подтверждён кредитором'),
                  value: verified,
                  onChanged: (v) => setState(() => verified = v),
                ),
                const Label('Применить с даты'),
                DateField(
                  from,
                  (v) => setState(() => from = v),
                  today: today,
                  first: widget.debt.schedule.effective,
                  last: DateTime(9998, 12, 31),
                ),
                for (final (i, row) in rows.indexed) ...[
                  gap,
                  Panel(
                    key: ObjectKey(row),
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text('Взнос ${i + 1}', style: section),
                          ),
                          if (rows.length > 1)
                            IconButton(
                              icon: const Icon(Icons.delete_outline),
                              tooltip: 'Убрать взнос',
                              onPressed: () => setState(() {
                                rows.removeAt(i);
                                row.dispose();
                              }),
                            ),
                        ],
                      ),
                      smallGap,
                      DateField(
                        row.date,
                        (v) => setState(() => row.date = v),
                        today: today,
                        first: from,
                        last: DateTime(9999, 12, 31),
                      ),
                      gap,
                      const Label('Сумма взноса'),
                      AmountField(row.amount),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Известна разбивка'),
                        value: row.known,
                        onChanged: (v) => setState(() => row.known = v),
                      ),
                      if (row.known) ...row.split.inputs(),
                    ],
                  ),
                ],
                if (rows.length < 600)
                  TextButton.icon(
                    onPressed: () => setState(
                      () => rows.add(_Line(followingMonth(rows.last.date))),
                    ),
                    icon: const Icon(Icons.add),
                    label: const Text('Добавить взнос'),
                  ),
                if (error != null) Notice(error!),
                Primary('Предпросмотр графика', preview, busy: busy),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
