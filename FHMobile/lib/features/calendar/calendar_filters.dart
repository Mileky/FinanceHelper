import 'package:material_ui/material_ui.dart';

import '../../core/network/api.dart';
import '../../core/network/calendar_models.dart';
import '../../core/network/errors.dart';
import '../../core/ui/date_field.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/style.dart';
import 'calendar_ui.dart';

typedef CalendarRange = ({DateTime from, DateTime to, CalendarFilters filters});

class CalendarFilterScreen extends StatefulWidget {
  const CalendarFilterScreen(this.api, this.period, this.today, {super.key});
  final FinanceApi api;
  final CalendarRange period;
  final DateTime today;
  @override
  State<CalendarFilterScreen> createState() => _CalendarFilterScreenState();
}

class _CalendarFilterScreenState extends State<CalendarFilterScreen> {
  late DateTime from = widget.period.from, to = widget.period.to;
  late final initial = widget.period.filters;
  late String? kind = initial.kind,
      status = initial.status,
      direction = initial.direction;
  late CalendarSource? account = initial.account,
      rule = initial.rule,
      debt = initial.debt,
      goal = initial.goal;
  String? busy, error;

  void reset() => setState(() {
    kind = status = direction = null;
    account = rule = debt = goal = null;
    error = null;
    from = DateTime(widget.today.year, widget.today.month);
    to = DateTime(from.year, from.month + 1, 0);
  });

  void apply() {
    final length = DateTime.utc(
      to.year,
      to.month,
      to.day,
    ).difference(DateTime.utc(from.year, from.month, from.day)).inDays;
    if (length < 0 || length >= 366) {
      setState(
        () => error = 'Начало должно быть не позже окончания. Выберите период до 366 дней включительно.',
      );
      return;
    }
    Navigator.pop(context, (
      from: from,
      to: to,
      filters: CalendarFilters(
        direction: direction,
        status: status,
        kind: kind,
        account: account,
        rule: rule,
        debt: debt,
        goal: goal,
      ),
    ));
  }

  Future<void> pickSource(
    String group,
    String heading,
    CalendarSource? current,
    ValueChanged<CalendarSource?> change,
  ) async {
    if (busy != null) return;
    setState(() {
      busy = heading;
      error = null;
    });
    try {
      final map = group == 'ACCOUNT'
          ? {
              for (final a in await widget.api.accountChoices())
                a.id: '${a.name}${a.archived ? ' · Архив' : ''}',
            }
          : {
              for (final s in await widget.api.calendarSources(group))
                s.id: s.name,
            };
      if (!mounted) return;
      setState(() => busy = null);
      final result = await chooseValue(
        context,
        heading,
        map,
        selected: current?.id,
      );
      if (result != null && mounted) {
        setState(() => change((id: result, name: map[result]!)));
      }
    } on ApiError catch (e) {
      if (mounted) {
        setState(() {
          busy = null;
          error = e.message;
        });
      }
    }
  }

  Widget choice(
    String label,
    String? value,
    VoidCallback pick,
    VoidCallback clear,
  ) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Label(label),
        Row(
          children: [
            Expanded(
              child: PickField(
                text: value ?? 'Все',
                hint: value == null,
                icon: Icons.filter_list_rounded,
                tap: pick,
              ),
            ),
            if (value != null)
              IconButton(
                tooltip: 'Сбросить · $label',
                icon: const Icon(Icons.close),
                onPressed: () => setState(clear),
              ),
          ],
        ),
        if (busy == label) const LinearProgressIndicator(),
      ],
    ),
  );

  Widget source(
    String title,
    String group,
    CalendarSource? current,
    ValueChanged<CalendarSource?> change,
  ) => choice(
    title,
    current?.name,
    () => pickSource(group, title, current, change),
    () => change(null),
  );

  Widget menu(
    String title,
    Map<String, String> values,
    String? current,
    ValueChanged<String?> change,
  ) => choice(title, values[current], () async {
    final next = await chooseValue(context, title, values, selected: current);
    if (next != null && mounted) setState(() => change(next));
  }, () => change(null));

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Фильтры календаря'),
      actions: [TextButton(onPressed: reset, child: const Text('Сбросить'))],
    ),
    body: Body(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Label('Период включительно'),
            DateField(
              from,
              (v) => setState(() => from = v),
              today: widget.today,
              last: DateTime(9999, 12, 31),
            ),
            const SizedBox(height: 8),
            DateField(
              to,
              (v) => setState(() => to = v),
              today: widget.today,
              last: DateTime(9999, 12, 31),
            ),
            const SizedBox(height: 16),
            menu('Тип события', sources, kind, (v) {
              kind = v;
              if (v != 'RECURRING') rule = null;
              if (v != 'DEBT') debt = null;
              if (v != 'GOAL') goal = null;
            }),
            menu('Статус', states, status, (v) => status = v),
            menu(
              'Направление',
              const {'EXPENSE': 'Расход', 'INCOME': 'Доход'},
              direction,
              (v) => direction = v,
            ),
            source('Счёт', 'ACCOUNT', account, (v) => account = v),
            if (kind == null || kind == 'RECURRING')
              source('Шаблон', 'RECURRING', rule, (v) {
                rule = v;
                if (v != null) kind = 'RECURRING';
              }),
            if (kind == null || kind == 'DEBT')
              source('Долг', 'DEBT', debt, (v) {
                debt = v;
                if (v != null) kind = 'DEBT';
              }),
            if (kind == null || kind == 'GOAL')
              source('Цель', 'GOAL', goal, (v) {
                goal = v;
                if (v != null) kind = 'GOAL';
              }),
            if (error != null) Notice(error!),
            Primary('Показать события', busy == null ? apply : null),
          ],
        ),
      ],
    ),
  );
}
