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
import '../../core/ui/style.dart';
import 'card_refund.dart';
import 'debt_schedule.dart';
import 'debt_ui.dart';
import 'payment_change.dart';
import 'statement_preview.dart';

const _titles = {
  DebtAction.statement: 'Выписка по карте',
  DebtAction.reconcile: 'Сверка остатка',
};
const _facts = {
  'PAYMENT': 'Платёж',
  'PURCHASE': 'Покупка',
  'REFUND': 'Возврат',
  'RECONCILIATION': 'Сверка',
  'STATEMENT': 'Выписка',
};

class RecordsScreen extends StatefulWidget {
  const RecordsScreen(
    this.api,
    this.debt, {
    this.calendar,
    this.focusId,
    super.key,
  });
  final BusinessCalendar? calendar;
  final String? focusId;
  final FinanceApi api;
  final Debt debt;
  @override
  State<RecordsScreen> createState() => _RecordsScreenState();
}

typedef _Records = ({Map<String, Account> accounts, List<DebtFact> facts});

class _RecordsScreenState extends State<RecordsScreen> {
  final searchField = TextEditingController();
  String get search => searchField.text.trim().toLowerCase();

  @override
  void dispose() {
    searchField.dispose();
    super.dispose();
  }

  late final focus = widget.focusId;
  BusinessCalendar get calendar => widget.calendar ?? BusinessCalendar('UTC');
  Future<void> change(Widget screen) async {
    final result = await openDebtPage<ReviewResult>(context, screen);
    if (mounted && result != null) finishReview(context, result);
  }

  late Future<_Records> data = load();
  Future<_Records> load() async => (
    accounts: {for (final a in await widget.api.accountChoices()) a.id: a},
    facts: await widget.api.debtFacts(widget.debt.id),
  );
  void reload() => setState(() {
    data = load();
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('История долга')),
    body: DebtBody(data, reload, (value) {
      final returned = <String, BigInt>{};
      for (final f in value.facts) {
        if (f.purchaseId != null) {
          returned[f.purchaseId!] =
              (returned[f.purchaseId] ?? BigInt.zero) + kopecks(f.amount);
        }
      }
      final d = widget.debt;
      final active = value.facts.where((f) => f.reversal == null).firstOrNull;
      final versions = {for (final f in value.facts) f.id: f.revision};
      final query = search;
      final visible = value.facts
          .where(
            (f) =>
                query.isEmpty ||
                [
                  f.merchant,
                  f.description,
                  f.mcc,
                  f.reference,
                  f.category,
                  f.reversal?['reason'],
                  ...f.allocations.map((a) => a.category.name),
                ].whereType<String>().join(' ').toLowerCase().contains(query),
          )
          .toList();
      final index = visible.indexWhere((f) => f.id == focus);
      if (index > 0) visible.insert(0, visible.removeAt(index));
      return Body(
        children: [
          Text(d.name, style: section),
          if (d.card && value.facts.isNotEmpty) ...[
            gap,
            TextField(
              decoration: const InputDecoration(
                hintText: 'Продавец, комментарий, MCC',
                prefixIcon: Icon(Icons.search),
              ),
              controller: searchField,
              onChanged: (_) => setState(() {}),
            ),
            if (visible.isEmpty) ...[
              gap,
              const Text('Ничего не найдено.', style: hint),
            ],
          ],
          gap,
          if (value.facts.isEmpty) const Text('Пока нет записей.', style: hint),
          for (final fact in visible) ...[
            Panel(
              color: fact.id == focus ? mist : Colors.white,
              children: [
                Text(
                  '${_facts[fact.kind] ?? fact.kind} · ${localDay(fact.date)}',
                  style: section,
                ),
                if (fact.reversal case final Json reversal) ...[
                  gap,
                  Notice(
                    [
                      if (reversal['replacement_id'] != null)
                        'Исправлен · новый платёж №${versions[reversal['replacement_id']] ?? '—'}'
                      else
                        'Платёж отменён',
                      reversal['reason'] as String,
                      'Исходная сумма исключена из итогов.',
                    ].join('\n'),
                    error: false,
                  ),
                ],
                if (fact.replaces != null)
                  Text(
                    'Взамен платежа №${versions[fact.replaces] ?? '—'}',
                    style: hint,
                  ),
                if (fact.kind == 'PAYMENT')
                  Text('Запись №${fact.revision}', style: hint),
                if (fact.merchant != null)
                  Text(
                    fact.merchant!,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                if (fact.description != null) Text(fact.description!),
                if (fact.mcc != null) Text('MCC ${fact.mcc}', style: hint),
                if (fact.statement != null)
                  ...statementMetrics(fact.statement!)
                else
                  Metric(
                    fact.kind == 'RECONCILIATION' ? 'Корректировка' : 'Сумма',
                    rub(fact.amount),
                    color: pine,
                  ),
                if (fact.confirmed != null)
                  Metric('По данным кредитора', rub(fact.confirmed!)),
                if (fact.accountId != null)
                  Text(
                    '${fact.kind == 'REFUND' ? 'Зачислено на счёт · ' : ''}${value.accounts[fact.accountId]?.name ?? 'Денежный счёт'}',
                  ),
                if (fact.kind == 'REFUND' && fact.accountId == null)
                  const Text('В счёт долга по карте', style: hint),
                for (final part in fact.allocations)
                  Metric(part.category.name, rub(part.amount)),
                for (final id in fact.matched)
                  Text('Зачтён платёж №${versions[id] ?? '—'}', style: hint),
                if (widget.debt.findRow(fact.installmentId ?? '')
                    case final Installment row)
                  Text('Взнос за ${localDay(row.due)}'),
                if (fact.category != null) Text(fact.category!),
                if (fact.split != null) ...[
                  smallGap,
                  Text(splitText(fact.split!)),
                ],
                if (fact.early != null && fact.early != '0.00')
                  Metric('В том числе досрочно', rub(fact.early!)),
                if (fact.option != null)
                  Text(options[fact.option] ?? fact.option!),
                smallGap,
                Text(
                  [
                    sourcesOfDebt[fact.source] ?? fact.source,
                    ?fact.reference,
                  ].join(' · '),
                  style: hint,
                ),
                if (fact.kind == 'PURCHASE') ...[
                  if (returned.containsKey(fact.id))
                    Metric(
                      'Уже возвращено',
                      rub(fromKopecks(returned[fact.id]!)),
                    ),
                  if (!d.closed &&
                      (returned[fact.id] ?? BigInt.zero) < kopecks(fact.amount))
                    TextButton(
                      onPressed: () => change(
                        CardRefundScreen(
                          widget.api,
                          calendar,
                          d,
                          fact,
                          value.accounts.values.toList(),
                        ),
                      ),
                      child: const Text('Оформить возврат'),
                    ),
                ],
                if (fact.activePayment &&
                    !d.closed &&
                    active?.id == fact.id &&
                    (d.lastFactId == null || d.lastFactId == fact.id) &&
                    fact.split != null) ...[
                  if (value.accounts[fact.accountId]?.archived != false)
                    const Text(
                      'Счёт списания недоступен. Изменить этот платёж нельзя.',
                      style: hint,
                    )
                  else if (d.schedule.revision > fact.revision &&
                      !value.facts.any(
                        (f) => f.reversal?['revision'] == d.schedule.revision,
                      ))
                    const Text(
                      'После платежа изменились условия или график. Изменить платёж нельзя.',
                      style: hint,
                    )
                  else ...[
                    const Divider(),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.edit_outlined),
                      label: const Text('Исправить платёж'),
                      onPressed: () => change(
                        PaymentChange(
                          widget.api,
                          calendar,
                          d,
                          fact,
                          value.accounts,
                          reverse: false,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => change(
                        PaymentChange(
                          widget.api,
                          calendar,
                          d,
                          fact,
                          value.accounts,
                          reverse: true,
                        ),
                      ),
                      child: const Text(
                        'Отменить платёж',
                        style: TextStyle(color: danger),
                      ),
                    ),
                  ],
                ] else if (fact.activePayment && !d.closed)
                  const Text(
                    'После платежа есть другие записи. Изменить его нельзя.',
                    style: hint,
                  ),
              ],
            ),
            gap,
          ],
        ],
      );
    }),
  );
}

class RecordEditor extends StatefulWidget {
  const RecordEditor(this.api, this.debt, this.action, {super.key});
  final FinanceApi api;
  final Debt debt;
  final DebtAction action;
  @override
  State<RecordEditor> createState() => _RecordEditorState();
}

class _RecordEditorState extends State<RecordEditor> {
  final form = GlobalKey<FormState>();
  Debt get d => widget.debt;
  DebtAction get action => widget.action;
  bool get statement => action == DebtAction.statement;
  bool get reconcile => action == DebtAction.reconcile;
  late final today = debtDay(d);
  late DateTime day = today,
      due = followingMonth(today),
      grace = followingMonth(today);
  final amount = TextEditingController(),
      minimum = TextEditingController(),
      target = TextEditingController(),
      reference = TextEditingController();
  bool hasMinimum = true, hasGrace = false, busy = false;
  String? error;
  @override
  void dispose() {
    for (final c in [amount, minimum, target, reference]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> save() async {
    if (!form.currentState!.validate() || busy) return;
    final value = decimal(amount.text);
    if (statement && !hasMinimum && !hasGrace) {
      setState(() => error = 'Укажите минимум или условия льготного периода.');
      return;
    }
    final draft = <String, dynamic>{
      'business_date': isoDay(day),
      if (reference.text.trim().isNotEmpty) 'reference': reference.text.trim(),
      if (statement)
        'statement': {
          if (hasMinimum) ...{
            'minimum_payment': decimal(minimum.text),
            'due_date': isoDay(due),
          },
          if (hasGrace) ...{
            'grace_amount': decimal(target.text),
            'grace_until': isoDay(grace),
          },
        }
      else
        'confirmed_balance': value,
    };
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (statement) {
        final preview = await widget.api.previewStatement(d, draft);
        if (!mounted) return;
        final result = await openDebtPage<ReviewResult>(
          context,
          StatementPreviewScreen(widget.api, d, draft, preview),
        );
        if (mounted && result != null) finishReview(context, result);
        return;
      }
      final preview = await widget.api.previewReconciliation(d, draft);
      if (!mounted) return;
      final result = await openDebtPage<ReviewResult>(
        context,
        _ReconcileScreen(widget.api, d, draft, preview),
      );
      if (mounted && result != null) finishReview(context, result);
    } on ApiError catch (e) {
      if (!mounted) return;
      if (reconcile && e.status == 409) {
        finishReview(context, ReviewResult.conflict);
      } else {
        setState(() => error = e.message);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(_titles[action]!)),
    body: Body(
      children: [
        AbsorbPointer(
          absorbing: busy,
          child: Form(
            key: form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(d.name, style: section),
                Metric('Текущий долг', rub(d.principal)),
                gap,
                Label(
                  statement
                      ? 'Дата выписки'
                      : reconcile
                      ? 'Дата сверки'
                      : 'Дата операции',
                ),
                DateField(
                  day,
                  (v) => setState(() {
                    day = v;
                    due = later(v, due);
                    grace = later(v, grace);
                  }),
                  today: today,
                  first: d.opening,
                ),
                if (statement) ...[
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Минимальный платёж'),
                    value: hasMinimum,
                    onChanged: (v) => setState(() => hasMinimum = v),
                  ),
                  if (hasMinimum) ...[
                    AmountField(minimum, zero: true),
                    gap,
                    const Label('Оплатить до'),
                    DateField(
                      due,
                      (v) => setState(() => due = v),
                      today: today,
                      first: day,
                      last: DateTime(9999, 12, 31),
                    ),
                  ],
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Льготный период'),
                    value: hasGrace,
                    onChanged: (v) => setState(() => hasGrace = v),
                  ),
                  if (hasGrace) ...[
                    const Label('Сумма для сохранения льготы'),
                    AmountField(target, zero: true),
                    gap,
                    const Label('Окончание льготного периода'),
                    DateField(
                      grace,
                      (v) => setState(() => grace = v),
                      today: today,
                      first: day,
                      last: DateTime(9999, 12, 31),
                    ),
                  ],
                ] else ...[
                  gap,
                  Label(reconcile ? 'Подтверждённый остаток' : 'Сумма'),
                  AmountField(amount, zero: reconcile),
                ],
                gap,
                DebtText('Документ или источник', reference, max: 200),
                gap,
                if (error != null) Notice(error!),
                Primary('Проверить', save, busy: busy),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

class _ReconcileScreen extends StatelessWidget {
  const _ReconcileScreen(this.api, this.debt, this.draft, this.preview);
  final FinanceApi api;
  final Debt debt;
  final Json draft;
  final ReconciliationPreview preview;

  Future<void> save(BuildContext context) async {
    final result = await review(
      context,
      'Подтвердить сверку?',
      [
        debt.name,
        displayDate(draft['business_date']),
        'Подтверждённый остаток · ${rub(draft['confirmed_balance'])}',
        'Изменение долга · ${rub(preview.difference)}',
        if (preview.schedule != null) 'Сохранится новая версия графика.',
        if (preview.reviewCreditor)
          'Взносы кредитора нужно проверить отдельно.',
        'Сверка корректирует капитал. Платёж не создаётся.',
      ].join('\n'),
      'Сохранить сверку',
      (key, _) async {
        await api.recordDebt(debt, DebtAction.reconcile, draft, key);
      },
      handleConflict: (e) => e.status == 409,
    );
    if (context.mounted) finishReview(context, result);
  }

  @override
  Widget build(BuildContext context) {
    final schedule = preview.schedule;
    final value = draft['confirmed_balance'] as String;
    final before = fromKopecks(kopecks(value) - kopecks(preview.difference));
    return Scaffold(
      appBar: AppBar(title: const Text('Результат сверки')),
      body: Body(
        children: [
          Panel(
            color: mist,
            children: [
              Text(debt.name, style: section),
              smallGap,
              Text(
                '${displayDate(draft['business_date'])} · ${draft['reference']}',
                style: hint,
              ),
              gap,
              Metric('По учёту на эту дату', rub(before)),
              Metric('По документу', rub(value)),
              Metric('Изменение долга', rub(preview.difference), color: pine),
              smallGap,
              const Text(
                'Изменение отражается в собственном капитале. Деньги со счёта не списываются.',
                style: hint,
              ),
            ],
          ),
          gap,
          if (preview.reviewCreditor) ...[
            const Notice(
              'Остались взносы, заданные вручную или кредитором. Проверьте их отдельно, даже если основной долг погашен.',
            ),
            gap,
          ],
          if (schedule != null) ...[
            const Text('Проект графика', style: section),
            smallGap,
            if (!schedule.items.any((row) => row.unpaid))
              const Text(
                'Неоплаченных взносов в новом графике нет.',
                style: hint,
              ),
            gap,
            ScheduleView(schedule),
          ] else
            const Text('Текущий график сохранится без изменений.', style: hint),
          gap,
          Primary('Подтвердить сверку', () => save(context)),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Изменить данные'),
          ),
        ],
      ),
    );
  }
}
