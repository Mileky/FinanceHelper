import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/debt_models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import '../calendar/calendar_ui.dart';
import '../imports/imports_screen.dart';
import 'card_purchase.dart';
import 'debt_due.dart';
import 'debt_editor.dart';
import 'debt_payment.dart';
import 'debt_records.dart';
import 'debt_schedule.dart';
import 'debt_redirect.dart';
import 'debt_ui.dart';

class DebtScreen extends StatefulWidget {
  const DebtScreen(this.api, this.calendar, this.id, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  final String id;
  @override
  State<DebtScreen> createState() => _DebtScreenState();
}

class _DebtScreenState extends State<DebtScreen> {
  late Future<Debt> data = widget.api.debt(widget.id);
  String? notice;
  void reload([ReviewResult? result]) => setState(() {
    notice = reviewNotice(result);
    data = widget.api.debt(widget.id);
  });
  Future<void> open(Widget screen) async {
    final result = await openDebtPage<ReviewResult>(context, screen);
    if (!mounted || result == null) return;
    if (result == ReviewResult.saved && screen is RecordsScreen) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Изменения сохранены в истории долга.')),
      );
    }
    reload(result);
  }

  Future<void> close(Debt debt) async {
    final result = await review(
      context,
      'Закрыть долг?',
      [
        debt.name,
        'Остаток равен нулю. История и предыдущие графики сохранятся.',
        if (debt.schedule.items.any((r) => r.unpaid)) 'В графике остались неоплаченные строки. Сверьте их с кредитором перед закрытием.',
        'Новые операции по этому обязательству станут недоступны.',
      ].join('\n'),
      'Закрыть',
      (key, _) async {
        await widget.api.recordDebt(debt, DebtAction.close, {}, key);
      },
      destructive: true,
    );
    if (mounted && result != ReviewResult.cancelled) reload(result);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Карточка долга'),
      actions: [
        IconButton(
          tooltip: 'Обновить',
          onPressed: reload,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: DebtBody(data, reload, content),
  );

  Widget content(Debt d) {
    final api = widget.api, calendar = widget.calendar;
    final row = d.next;
    final balance = d.balance;
    final rate = d.terms['annual_rate'] as String?;
    final status = switch (d.status) {
      'CLOSED' => 'Закрыт',
      'PAID' => 'Погашен',
      _ => 'Активен',
    };
    void record(DebtAction action) => open(RecordEditor(api, d, action));
    return Body(
      children: [
        if (notice != null) Notice(notice!),
        Panel(
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(kinds[d.kind]!, style: hint),
                StateLabel(status, d.closed ? muted : pine),
              ],
            ),
            smallGap,
            Text(d.name, style: title),
            Text(d.creditor, style: hint),
            gap,
            const Text('Основной долг по учёту', style: hint),
            Text(rub(d.principal), style: title.copyWith(color: pine)),
            if (d.status == 'ACTIVE' && row == null) ...[
              smallGap,
              Text(noDueDate(d)),
              TextButton.icon(
                onPressed: () => open(ScheduleEntry(api, d)),
                icon: const Icon(Icons.calendar_month_outlined),
                label: const Text('Указать график'),
              ),
            ],
            if (d.overdue != '0.00')
              Metric('Просрочено', rub(d.overdue), color: danger),
            if (d.limit != null) Metric('Кредитный лимит', rub(d.limit!)),
            const Divider(height: 24),
            Metric('Расчётный остаток', rub(balance['calculated'] as String)),
            Metric(
              'Подтверждённый остаток',
              moneyValue(balance['bank_confirmed'] as String?),
            ),
            if (balance['confirmed_at'] case final String date)
              Metric('Последняя сверка', displayDate(date)),
            if (balance['drift'] case final String value)
              Metric('Расхождение', rub(value)),
            if (balance['planned'] case final String value)
              Metric('По графику', rub(value)),
            ...warnings(
              d.warnings.where((v) => v != 'OVERDUE' && v != 'NO_SCHEDULE'),
            ),
          ],
        ),
        gap,
        if (d.closed)
          RedirectOffers(api, calendar, debtId: d.id, key: ObjectKey(d)),
        if (!d.closed) ...[
          if (row != null) ...[
            Panel(
              children: [
                Text(
                  row.status == 'OVERDUE'
                      ? 'Просроченный взнос'
                      : 'Ближайший взнос',
                  style: section,
                ),
                smallGap,
                Metric(
                  'Срок',
                  localDay(row.due),
                  color: row.status == 'OVERDUE' ? danger : ink,
                ),
                Metric('По графику', rub(row.amount)),
                Metric('Оплачено', rub(row.paid)),
                Metric('Осталось', rub(row.remaining), color: pine),
                Text(sourcesOfDebt[row.source] ?? row.source, style: hint),
              ],
            ),
            gap,
          ],
          if (row != null || d.principal != '0.00')
            Primary(
              'Внести платёж',
              () => open(
                DebtPaymentScreen(
                  api,
                  calendar,
                  d.id,
                  installmentId: row?.id,
                  remaining: row?.remaining,
                ),
              ),
            ),
          if (!d.card && d.principal != '0.00') ...[
            smallGap,
            OutlinedButton.icon(
              icon: const Icon(Icons.fast_forward_rounded),
              label: const Text('Досрочное погашение'),
              onPressed: () =>
                  open(DebtPaymentScreen(api, calendar, d.id, earlyOnly: true)),
            ),
          ],
        ],
        if (d.card) ...[
          gap,
          Panel(
            children: [
              const Text('Кредитная карта', style: section),
              if (d.statement != null) ...statementMetrics(d.statement!),
              Metric('Льготный период', switch (d.grace) {
                'PENDING' => 'Ожидает оплаты',
                'EXPIRED' => 'Срок истёк',
                'COVERED' => 'Сумма покрыта',
                _ => 'Нет данных',
              }),
              const Text('Право на льготу определяет кредитор.', style: hint),
              if (!d.closed) ...[
                gap,
                OutlinedButton(
                  onPressed: () => open(CardPurchaseScreen(api, d)),
                  child: const Text('Добавить покупку'),
                ),
                TextButton(
                  onPressed: () => record(DebtAction.statement),
                  child: const Text('Внести выписку'),
                ),
                TextButton.icon(
                  icon: const Icon(Icons.upload_file_rounded),
                  label: const Text('Импорт операций карты'),
                  onPressed: () async {
                    await openDebtPage<void>(
                      context,
                      ImportsScreen(api, calendar, card: d),
                    );
                    if (mounted) reload();
                  },
                ),
                const Text(
                  'Для возврата откройте покупку в истории долга.',
                  style: hint,
                ),
              ],
            ],
          ),
        ],
        gap,
        Panel(
          children: [
            _Link(
              Icons.calendar_month_rounded,
              'График платежей',
              () => open(ScheduleScreen(api, calendar, d)),
            ),
            _Link(
              Icons.history_rounded,
              'История долга',
              () => open(RecordsScreen(api, d, calendar: calendar)),
            ),
            if (!d.closed) ...[
              _Link(
                Icons.fact_check_outlined,
                'Сверить остаток',
                () => record(DebtAction.reconcile),
              ),
              _Link(
                Icons.tune_rounded,
                'Изменить условия',
                () => open(DebtEditor(api, calendar, debt: d)),
              ),
            ],
          ],
        ),
        gap,
        Panel(
          children: [
            const Text('Условия и начисления', style: section),
            smallGap,
            Metric('Остаток на ${localDay(d.opening)}', rub(d.openingBalance)),
            Text(sourcesOfDebt[d.openingSource]!, style: hint),
            Metric('Часовой пояс', d.zone),
            Metric(
              'Годовая ставка',
              rate == null ? 'Нет данных' : '${ratePct(rate)}%',
            ),
            Metric(
              'График',
              sourcesOfDebt[d.schedule.source] ?? d.schedule.source,
            ),
            if (d.calculated) Metric('Метод', methods[d.terms['method']]!),
            if (d.terms['minimum_payment'] case final String min)
              Metric('Минимальный платёж', rub(min)),
            const Divider(),
            Metric('Выплачено процентов', rub(d.interest)),
            Metric('Комиссии', rub(d.fees)),
            Metric('Штрафы и пени', rub(d.penalties)),
            Metric(
              'Будущие начисления',
              d.schedule.items.isEmpty ||
                      d.warnings.contains('UNKNOWN_ALLOCATION')
                  ? 'Нет данных'
                  : rub(d.charges),
            ),
            ...calculationNotes(
              d.schedule.assumptions.where(
                (v) => !const {
                  'START_INCLUSIVE_END_EXCLUSIVE',
                  'ESTIMATED',
                }.contains(v),
              ),
            ),
          ],
        ),
        if (!d.closed && d.principal == '0.00')
          TextButton(
            onPressed: () => close(d),
            child: const Text('Закрыть долг', style: TextStyle(color: danger)),
          ),
      ],
    );
  }
}

class _Link extends StatelessWidget {
  const _Link(this.icon, this.label, this.onTap);
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: Icon(icon, color: pine),
    title: Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: onTap,
  );
}
