import 'package:material_ui/material_ui.dart';
import 'package:timezone/timezone.dart' as tz;

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/calendar_models.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/date_field.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import 'calendar_ui.dart';
import 'plan_fields.dart';

class RuleEditor extends StatefulWidget {
  const RuleEditor(
    this.api,
    this.calendar,
    this.catalog, {
    this.rule,
    this.singleDate,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final CalendarCatalog catalog;
  final Recurrence? rule;
  final DateTime? singleDate;
  @override
  State<RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<RuleEditor> {
  Recurrence? get rule => widget.rule;
  final form = GlobalKey<FormState>();
  late final name = TextEditingController(text: rule?.name);
  late final amount = TextEditingController(
    text: rule?.amount.replaceAll('.', ','),
  );
  late final interval = TextEditingController(
    text: (rule?.interval ?? 1).toString(),
  );
  late String direction = rule?.direction ?? 'EXPENSE',
      frequency =
          widget.singleDate != null ||
              (rule != null && rule!.start == rule!.end)
          ? 'ONCE'
          : rule?.frequency ?? 'MONTH',
      zone = rule?.zone ?? widget.calendar.name;
  late bool estimated = rule?.estimated ?? false;
  late Account? account = widget.catalog.accounts[rule?.accountId];
  late Category? category = widget.catalog.categories[rule?.categoryId];
  DateTime get today => BusinessCalendar(zone).today;
  DateTime get oldToday => BusinessCalendar(rule!.zone).today;
  DateTime get earliest => nextDay(oldToday.isAfter(today) ? oldToday : today);
  bool get once => frequency == 'ONCE';
  late DateTime start = rule?.start ?? widget.singleDate ?? today;
  late DateTime? end = once ? null : rule?.end;
  late DateTime effective = earliest;
  String? error;

  @override
  void dispose() {
    name.dispose();
    interval.dispose();
    amount.dispose();
    super.dispose();
  }

  Future<void> save() async {
    FocusScope.of(context).unfocus();
    setState(() => error = null);
    if (!form.currentState!.validate()) return;
    if (account?.archived != false || category?.archived != false) {
      setState(() => error = 'Выберите действующие счёт и категорию.');
      return;
    }
    if (once && rule != null && start.isBefore(effective)) {
      setState(() => error = 'Выберите дату события не раньше даты изменения.');
      return;
    }
    if (!once &&
        end != null &&
        (end!.isBefore(start) || rule != null && end!.isBefore(effective))) {
      setState(
        () =>
            error = 'Окончание не может быть раньше начала или даты изменения.',
      );
      return;
    }
    final input = RecurrenceInput(
      name: name.text.trim(),
      amount: decimal(amount.text)!,
      estimated: estimated,
      accountId: account!.id,
      category: category!,
      frequency: once ? 'DAY' : frequency,
      interval: once ? 1 : int.parse(interval.text.trim(), radix: 10),
      start: isoDay(start),
      end: once
          ? isoDay(start)
          : end == null
          ? null
          : isoDay(end!),
      zone: zone,
    );
    final result = await review(
      context,
      rule == null ? 'Создать шаблон?' : 'Изменить шаблон?',
      [
        input.name,
        '${operationLabel(direction)} · ${estimated ? 'около ' : ''}${rub(input.amount)}',
        '${account!.name} · ${category!.name}',
        if (once || end == start)
          'Однократно · ${localDay(start)}'
        else
          '${cadence(frequency, input.interval)} с ${localDay(start)}${end == null ? '' : ' по ${localDay(end!)}'}',
        zone,
        if (rule != null)
          'С ${localDay(effective)} обновятся будущие события без оплат. Пропущенные события сохранятся.',
        '\nПлан не меняет баланс счёта.',
      ].join('\n'),
      rule == null ? 'Создать' : 'Сохранить',
      (key, _) async {
        await widget.api.saveRecurrence(
          input,
          key,
          previous: rule,
          effective: rule == null ? null : isoDay(effective),
        );
      },
    );
    if (mounted && result != ReviewResult.cancelled) {
      Navigator.pop(context, result);
    }
  }

  Future<void> selectZone() async {
    final result = await chooseValue(context, 'Часовой пояс', {
      for (final z in tz.timeZoneDatabase.locations.keys)
        if (z == 'UTC' || z.contains('/')) z: z,
    }, selected: zone);
    if (!mounted || result == null) return;
    setState(() {
      zone = result;
      if (rule != null && effective.isBefore(earliest)) effective = earliest;
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(rule == null ? 'Новый шаблон' : 'Изменить шаблон'),
    ),
    body: Body(
      children: [
        Form(
          key: form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                children: [
                  for (final key in ['EXPENSE', 'INCOME'])
                    ChoiceChip(
                      label: Text(operationLabel(key)),
                      selected: direction == key,
                      onSelected: (v) {
                        if (v) {
                          setState(() {
                            direction = key;
                            category = null;
                          });
                        }
                      },
                    ),
                ],
              ),
              const SizedBox(height: 12),
              const Label('Название'),
              TextFormField(
                controller: name,
                decoration: const InputDecoration(hintText: 'Например, аренда'),
                textCapitalization: TextCapitalization.sentences,
                validator: (v) =>
                    v!.trim().isEmpty || v.trim().runes.length > 120
                    ? 'Введите от 1 до 120 символов'
                    : null,
              ),
              const SizedBox(height: 14),
              const Label('Сумма по плану'),
              AmountField(amount),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Примерная сумма'),
                subtitle: const Text('Итог можно уточнить при подтверждении'),
                value: estimated,
                onChanged: (v) => setState(() => estimated = v),
              ),
              const SizedBox(height: 8),
              PlanFields(
                catalog: widget.catalog,
                direction: direction,
                account: account,
                category: category,
                onAccount: (v) => setState(() => account = v),
                onCategory: (v) => setState(() => category = v),
              ),
              const SizedBox(height: 24),
              const Text('Расписание', style: section),
              const SizedBox(height: 14),
              const Label('Периодичность'),
              PickField(
                text: periods[frequency]!,
                icon: Icons.repeat_rounded,
                tap: () async {
                  final result = await chooseValue(
                    context,
                    'Периодичность',
                    periods,
                    selected: frequency,
                  );
                  if (mounted && result != null) {
                    setState(() => frequency = result);
                  }
                },
              ),
              const SizedBox(height: 12),
              if (!once) ...[
                const Label('Интервал'),
                TextFormField(
                  controller: interval,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    prefixText: 'Раз в ',
                    suffixText: const {
                      'DAY': 'дн.',
                      'WEEK': 'нед.',
                      'MONTH': 'мес.',
                      'YEAR': 'г.',
                    }[frequency],
                  ),
                  validator: (v) {
                    final n = int.tryParse(v!.trim(), radix: 10);
                    return n == null || n < 1 || n > 2147483647
                        ? 'Введите целое число от 1 до 2147483647'
                        : null;
                  },
                ),
                const SizedBox(height: 14),
              ] else
                const SizedBox(height: 8),
              Label(once ? 'Дата события' : 'Первая дата'),
              DateField(
                start,
                (v) => setState(() {
                  start = v;
                  if (end?.isBefore(start) == true) end = start;
                }),
                today: today,
                last: DateTime(9999, 12, 31),
              ),
              if (frequency == 'MONTH' && start.day > 28 ||
                  frequency == 'YEAR' && start.month == 2 && start.day == 29)
                const Text(
                  'Если такой даты нет, событие попадёт на последний день месяца.',
                  style: TextStyle(color: muted),
                ),
              if (!once) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Указать последнюю дату'),
                  value: end != null,
                  onChanged: (v) => setState(() => end = v ? start : null),
                ),
                if (end != null) ...[
                  DateField(
                    end!,
                    (v) => setState(() => end = v),
                    today: today,
                    first: start,
                    last: DateTime(9999, 12, 31),
                  ),
                  if (end == start)
                    const Text(
                      'В календаре появится одно событие.',
                      style: TextStyle(color: muted),
                    ),
                  const SizedBox(height: 14),
                ],
              ] else
                const SizedBox(height: 14),
              const Label('Часовой пояс'),
              PickField(text: zone, icon: Icons.public, tap: selectZone),
              if (rule != null) ...[
                const SizedBox(height: 16),
                const Label('Применить изменения с'),
                DateField(
                  effective,
                  (v) => setState(() => effective = v),
                  today: oldToday,
                  first: earliest,
                  last: yearAhead(oldToday),
                ),
                const Text(
                  'С этой даты обновятся будущие события без оплат.',
                  style: TextStyle(color: muted),
                ),
              ],
              const SizedBox(height: 20),
              if (error != null) Notice(error!),
              Primary('Проверить шаблон', save),
            ],
          ),
        ),
      ],
    ),
  );
}
