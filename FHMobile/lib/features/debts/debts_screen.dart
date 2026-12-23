import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/debt_models.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import '../calendar/calendar_ui.dart';
import 'debt_due.dart';
import 'debt_editor.dart';
import 'debt_schedule.dart';
import 'debt_screen.dart';
import 'debt_scenarios.dart';
import 'debt_redirect.dart';
import 'debt_ui.dart';

typedef _Book = ({List<Debt> debts, Json dashboard});

class DebtsScreen extends StatefulWidget {
  const DebtsScreen(this.api, this.calendar, {this.initialMonth, super.key});
  final DateTime? initialMonth;
  final FinanceApi api;
  final BusinessCalendar calendar;
  @override
  State<DebtsScreen> createState() => _DebtsScreenState();
}

class _DebtsScreenState extends State<DebtsScreen> {
  late DateTime month = widget.initialMonth ?? widget.calendar.today;
  late Future<_Book> data = load();
  String? notice;
  Future<_Book> load() async {
    final day = isoDay(month).substring(0, 7);
    final debts = await widget.api.debts();
    return (debts: debts, dashboard: await widget.api.debtDashboard(day));
  }

  void reload([ReviewResult? result]) => setState(() {
    notice = reviewNotice(result);
    data = load();
  });
  void move(int delta) {
    month = DateTime(month.year, month.month + delta);
    reload();
  }

  Future<void> create() async {
    final result = await openDebtPage<ReviewResult>(
      context,
      DebtEditor(widget.api, widget.calendar),
    );
    if (mounted && result != null) reload(result);
  }

  Future<void> open(Debt d) async {
    await openDebtPage<void>(
      context,
      DebtScreen(widget.api, widget.calendar, d.id),
    );
    if (mounted) reload();
  }

  Widget tile(Debt d) {
    final row = d.next;
    final late = d.overdue != '0.00';
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: Colors.white,
        clipBehavior: Clip.antiAlias,
        borderRadius: BorderRadius.circular(18),
        child: ListTile(
          onTap: () => open(d),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 8,
          ),
          leading: CircleAvatar(
            radius: 20,
            backgroundColor: late ? const Color(0xffffefeb) : mist,
            child: Icon(
              switch (d.kind) {
                'CARD' => Icons.credit_card,
                'MORTGAGE' => Icons.home_outlined,
                'AUTO' => Icons.directions_car_outlined,
                'PERSONAL' => Icons.person_outline,
                _ => Icons.account_balance_outlined,
              },
              color: late ? danger : pine,
              size: 20,
            ),
          ),
          title: Text(d.name, style: section),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(d.creditor, style: hint),
              smallGap,
              Text(rub(d.principal), style: section.copyWith(color: pine)),
              if (d.closed || d.status == 'PAID')
                Text(d.closed ? 'Закрыт' : 'Погашен')
              else if (late)
                Text(
                  'Просрочено  ${rub(d.overdue)}',
                  style: const TextStyle(
                    color: danger,
                    fontWeight: FontWeight.w700,
                  ),
                )
              else if (row != null)
                Text('${localDay(row.due)} · ${rub(row.remaining)}')
              else ...[
                Text(noDueDate(d), style: hint),
                TextButton(
                  onPressed: () async {
                    final result = await openDebtPage<ReviewResult>(
                      context,
                      ScheduleEntry(widget.api, d),
                    );
                    if (mounted && result != null) reload(result);
                  },
                  child: const Text('Указать график'),
                ),
              ],
            ],
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Долги и кредиты'),
      actions: [
        IconButton(
          tooltip: 'Обновить',
          onPressed: reload,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: DebtBody(data, reload, (value) {
      final list = value.debts, summary = value.dashboard;
      final active = list.where((d) => d.status == 'ACTIVE').toList()
        ..sort((a, b) {
          final first = a.next?.due, second = b.next?.due;
          if (first == null && second == null) return a.name.compareTo(b.name);
          if (first == null) return 1;
          if (second == null) return -1;
          return first.compareTo(second);
        });
      final finished = list.where((d) => d.status != 'ACTIVE');
      final unknown = summary['unknown_minimum'] == true;
      final dated = scheduledDebt(list, month);
      final undated = undatedDebt(summary['unpaid'], dated);
      final percent = summary['burden_percent'] as String?;
      return Body(
        children: [
          if (notice != null) Notice(notice!),
          Panel(
            children: [
              const Text('Общий долг сейчас', style: hint),
              Text(
                rub(summary['total_debt'] as String),
                style: title.copyWith(color: pine),
              ),
              if (summary['overdue'] != '0.00')
                Metric(
                  'Просрочено',
                  rub(summary['overdue'] as String),
                  color: danger,
                ),
              if (summary['next'] case final Json next)
                Metric(
                  '${next['status'] == 'OVERDUE' ? 'Срок взноса' : 'Ближайший взнос'} · ${displayDate(next['due_date'] as String)}',
                  rub(next['remaining'] as String),
                ),
              const Divider(),
              Row(
                children: [
                  IconButton(
                    onPressed: () => move(-1),
                    tooltip: 'Предыдущий месяц',
                    icon: const Icon(Icons.chevron_left_rounded),
                  ),
                  Expanded(
                    child: Text(
                      humanDate(month, monthOnly: true),
                      textAlign: TextAlign.center,
                      style: section,
                    ),
                  ),
                  IconButton(
                    onPressed: () => move(1),
                    tooltip: 'Следующий месяц',
                    icon: const Icon(Icons.chevron_right_rounded),
                  ),
                ],
              ),
              Metric(
                'Обязательные взносы за месяц',
                rub(summary['due'] as String),
              ),
              Metric('Внесено за месяц', rub(summary['payments'] as String)),
              if (undated == null) ...[
                Metric('Всего осталось внести', rub(summary['unpaid'])),
                const Text(
                  'Суммы изменились. Обновите сводку для сверки с графиком.',
                  style: hint,
                ),
              ] else ...[
                Metric(
                  'Осталось по графику',
                  rub(fromKopecks(dated)),
                  color: pine,
                ),
                if (undated > BigInt.zero) ...[
                  Metric(
                    'Ещё по долгам без даты',
                    rub(fromKopecks(undated)),
                    color: amberInk,
                  ),
                  const Text(
                    'Расчётные минимумы не видны в календаре. Укажите график в карточке долга.',
                    style: hint,
                  ),
                  if (dated > BigInt.zero)
                    Metric('Всего осталось внести', rub(summary['unpaid'])),
                ],
              ],
              Metric(
                'Долговая нагрузка',
                percent == null
                    ? 'Нет данных'
                    : '${percent.replaceAll('.', ',')} %',
              ),
              if (unknown)
                const Text(
                  'Часть минимумов неизвестна. Учтены только известные суммы.',
                  style: hint,
                ),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('Состав платежей'),
                children: [
                  for (final e in components.entries)
                    Metric(e.value, rub(summary[e.key] as String)),
                ],
              ),
            ],
          ),
          gap,
          Primary('Добавить долг', create, icon: Icons.add),
          if (list.isNotEmpty)
            TextButton.icon(
              onPressed: () async {
                await openDebtPage<void>(
                  context,
                  DebtScenarios(widget.api, widget.calendar, list),
                );
                if (mounted) reload();
              },
              icon: const Icon(Icons.compare_arrows_rounded),
              label: const Text('Сравнить способы погашения'),
            ),
          gap,
          if (finished.any((d) => d.closed) && active.isNotEmpty)
            RedirectOffers(widget.api, widget.calendar, key: ObjectKey(list)),
          if (list.isEmpty)
            const Text(
              'Начните с текущего остатка. Историю выдачи кредита восстанавливать не нужно.',
              style: hint,
            ),
          if (active.isNotEmpty) ...[
            const Text('Активные', style: section),
            smallGap,
            ...active.map(tile),
          ],
          if (finished.isNotEmpty) ...[
            const Text('Погашенные и закрытые', style: section),
            smallGap,
            ...finished.map(tile),
            if (active.any((d) => d.principal != '0.00'))
              const Text(
                'В сравнении способов погашения можно направить освободившийся платёж на другие долги.',
                style: hint,
              ),
          ],
        ],
      );
    }),
  );
}
