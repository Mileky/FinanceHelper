import 'package:material_ui/material_ui.dart';

import '../../core/ui/date_field.dart';
import '../../core/ui/field_feedback.dart';
import 'planning_ui.dart';

class GoalEditor extends StatefulWidget {
  const GoalEditor(
    this.api,
    this.calendar,
    this.accounts, {
    this.goal,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final List<Account> accounts;
  final Goal? goal;
  @override
  State<GoalEditor> createState() => _GoalEditorState();
}

class _GoalEditorState extends State<GoalEditor>
    with FieldFeedback<GoalEditor> {
  final form = GlobalKey<FormState>();
  late final name = TextEditingController(text: widget.goal?.name);
  late final target = TextEditingController(
    text: amountText(widget.goal?.target),
  );
  late final priority = TextEditingController(
    text: '${widget.goal?.priority ?? 1}',
  );
  late final today = widget.calendar.today;
  late DateTime date =
      widget.goal?.date ?? DateTime(today.year, today.month + 7, 0);
  final initial = <Account, TextEditingController>{};

  @override
  void dispose() {
    for (final c in [name, target, priority, ...initial.values]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> addAccount() async {
    final a = await pickAccount(
      context,
      eligible,
      heading: 'Счёт для накоплений',
    );
    if (mounted && a != null) {
      changeField(() => initial[a] = TextEditingController());
    }
  }

  List<Account> get eligible => widget.accounts
      .where(
        (a) =>
            !a.archived &&
            !initial.containsKey(a) &&
            kopecks(a.available) > BigInt.zero,
      )
      .toList();
  Future<void> save() async {
    if (!form.currentState!.validate()) return;
    final goal = widget.goal;
    final amount = decimal(target.text)!;
    final body = <String, dynamic>{
      'name': name.text.trim(),
      'target_amount': amount,
      'target_date': isoDay(date),
      'priority': int.parse(priority.text.trim()),
      if (initial.isNotEmpty)
        'allocations': [
          for (final entry in initial.entries)
            {'account_id': entry.key.id, 'amount': decimal(entry.value.text)!},
        ],
    };
    final result = await review(
      context,
      goal == null ? 'Создать цель?' : 'Изменить цель?',
      [
        '${name.text.trim()} · ${rub(amount)} к ${localDay(date)}',
        'Приоритет ${body['priority']}',
        for (final e in initial.entries)
          '${e.key.name} · закрепить ${rub(decimal(e.value.text)!)}',
        if (goal != null)
          'Уже закреплено ${rub(goal.allocated)}. Эта сумма сохранится.',
        'Баланс счетов не изменится.',
      ].join('\n'),
      goal == null ? 'Создать' : 'Сохранить',
      (key, _) async {
        if (goal == null) {
          await widget.api.createGoal(body, key);
        } else {
          await widget.api.updateGoal(goal, body, key);
        }
      },
      onInvalid: showIssues,
    );
    if (mounted) finishReview(context, result);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.goal == null ? 'Новая цель' : 'Изменить цель'),
    ),
    body: Body(
      children: [
        Form(
          key: form,
          onChanged: clearIssues,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Panel(
                children: [
                  ShortTextField(
                    'Название цели',
                    name,
                    example: 'Например, первый взнос',
                  ),
                  ?fieldHint('name'),
                  gap,
                  const Label('Нужно накопить'),
                  AmountField(target),
                  ?fieldHint('target_amount'),
                  gap,
                  const Label('Желаемая дата'),
                  DateField(
                    date,
                    (d) => changeField(() => date = d),
                    today: today,
                    last: DateTime(9999, 12, 31),
                  ),
                  ?fieldHint('target_date'),
                  gap,
                  PriorityField(priority),
                  ?fieldHint('priority'),
                ],
              ),
              if (widget.goal == null) ...[
                gap,
                Panel(
                  children: [
                    const Text('Уже накоплено', style: section),
                    smallGap,
                    const Text(
                      'Можно закрепить свободные деньги с нескольких счетов сразу или сделать это позже.',
                      style: hint,
                    ),
                    ?fieldHint('allocations'),
                    for (final (i, entry) in initial.entries.indexed) ...[
                      gap,
                      Row(
                        children: [
                          Expanded(child: Text(entry.key.name, style: section)),
                          IconButton(
                            tooltip: 'Убрать счёт',
                            onPressed: () => changeField(
                              () => initial.remove(entry.key)?.dispose(),
                            ),
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                      AllocationField(
                        key: ValueKey(entry.key.id),
                        controller: entry.value,
                        limit: kopecks(entry.key.available),
                      ),
                      ?fieldHint('allocations[$i]', nested: true),
                    ],
                    if (eligible.isNotEmpty)
                      TextButton.icon(
                        onPressed: addAccount,
                        icon: const Icon(Icons.add),
                        label: const Text('Выбрать счёт'),
                      ),
                  ],
                ),
              ],
              gap,
              Primary(
                widget.goal == null ? 'Создать цель' : 'Сохранить изменения',
                save,
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class ReserveEditor extends StatefulWidget {
  const ReserveEditor(this.api, this.reserve, {super.key});
  final FinanceApi api;
  final Reserve reserve;
  @override
  State<ReserveEditor> createState() => _ReserveEditorState();
}

class _ReserveEditorState extends State<ReserveEditor>
    with FieldFeedback<ReserveEditor> {
  Reserve get r => widget.reserve;
  late bool manual = r.manual, custom = r.custom != null;
  late int months = r.months;
  final form = GlobalKey<FormState>();
  late final essential = TextEditingController(
    text: manual ? amountText(r.essential) : '',
  );
  late final target = TextEditingController(text: amountText(r.custom));
  late final priority = TextEditingController(text: '${r.priority}');
  @override
  void dispose() {
    essential.dispose();
    target.dispose();
    priority.dispose();
    super.dispose();
  }

  String? get estimate {
    if (custom) return decimal(target.text);
    final value = manual
        ? decimal(essential.text)
        : r.manual
        ? null
        : r.essential;
    return value == null || kopecks(value) <= BigInt.zero
        ? null
        : fromKopecks(kopecks(value) * BigInt.from(months));
  }

  Future<void> save() async {
    if (!form.currentState!.validate()) return;
    final body = <String, dynamic>{
      'enabled': true,
      'priority': int.parse(priority.text.trim()),
      'months_target': months,
      'essential_monthly': manual ? decimal(essential.text) : '0.00',
      'custom_target_amount': custom ? decimal(target.text) : '0.00',
    };
    final result = await review(
      context,
      r.active ? 'Изменить подушку?' : 'Включить подушку?',
      '${estimate == null ? 'Цель на $months мес. по истории расходов' : 'Цель · ${rub(estimate!)}'}\nЗакреплено ${rub(r.allocated)}. Настройки повлияют на следующий расчёт плана. Автоматических списаний нет.',
      r.active ? 'Сохранить' : 'Включить',
      (key, _) async {
        await widget.api.configureReserve(r, body, key);
      },
      onInvalid: showIssues,
    );
    if (mounted) finishReview(context, result);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Настройка подушки')),
    body: Body(
      children: [
        Form(
          key: form,
          onChanged: clearIssues,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Panel(
                children: [
                  const Text('Необходимые расходы', style: section),
                  smallGap,
                  const Text(
                    'Для расчёта берём среднее за три полных месяца с учётом обязательных выплат по долгам.',
                    style: hint,
                  ),
                  if (!r.manual)
                    Metric(
                      'В месяц',
                      r.essential == '0.00' ? 'Нет данных' : rub(r.essential),
                    ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Задать расходы вручную'),
                    value: manual,
                    onChanged: (v) => changeField(() => manual = v),
                  ),
                  if (manual) ...[
                    const Label('В месяц'),
                    AmountField(essential, onChanged: (_) => setState(() {})),
                    ?fieldHint('essential_monthly'),
                  ],
                ],
              ),
              gap,
              Panel(
                children: [
                  const Text('Размер подушки', style: section),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Своя сумма'),
                    value: custom,
                    onChanged: (v) => changeField(() => custom = v),
                  ),
                  if (custom)
                    AmountField(target, onChanged: (_) => setState(() {}))
                  else
                    Wrap(
                      spacing: 8,
                      children: [
                        for (var n = 3; n <= 6; n++)
                          ChoiceChip(
                            label: Text('$n мес.'),
                            selected: n == months,
                            onSelected: (_) => changeField(() => months = n),
                          ),
                      ],
                    ),
                  ?fieldHint('months_target'),
                  ?fieldHint('custom_target_amount'),
                  gap,
                  PriorityField(priority),
                  ?fieldHint('priority'),
                  gap,
                  if (estimate != null)
                    Metric('Целевая сумма', rub(estimate!), color: pine)
                  else
                    const Text(
                      'При нехватке истории укажите расходы вручную или задайте свою сумму. Покрытие появится, когда будут известны расходы.',
                      style: hint,
                    ),
                ],
              ),
              gap,
              Primary(
                r.active ? 'Сохранить настройки' : 'Включить подушку',
                save,
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class AllocationField extends StatelessWidget {
  const AllocationField({
    required this.controller,
    required this.limit,
    this.current,
    super.key,
  });
  final TextEditingController controller;
  final BigInt limit;
  final String? current;
  @override
  Widget build(BuildContext context) => TextFormField(
    controller: controller,
    autovalidateMode: AutovalidateMode.onUserInteraction,
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    decoration: InputDecoration(
      hintText: '0,00',
      suffixText: '₽',
      helperText: 'Максимум ${rub(fromKopecks(limit))}',
      errorMaxLines: 2,
    ),
    validator: (s) {
      final amount = decimal(s!);
      if (amount == null ||
          amount.startsWith('-') ||
          (amount == '0.00' && current == null)) {
        return 'Проверьте сумму';
      }
      if (kopecks(amount) > limit) {
        return 'Недостаточно свободных денег. Доступно ${rub(fromKopecks(limit))}';
      }
      if (amount == current) return 'Укажите новую сумму';
      return null;
    },
  );
}

class AllocationEditor extends StatefulWidget {
  const AllocationEditor(
    this.api,
    this.fund,
    this.account, {
    this.planned,
    super.key,
  });
  final FinanceApi api;
  final Fund fund;
  final Account account;
  final String? planned;
  @override
  State<AllocationEditor> createState() => _AllocationEditorState();
}

class _AllocationEditorState extends State<AllocationEditor>
    with FieldFeedback<AllocationEditor> {
  final form = GlobalKey<FormState>();
  Account get account => widget.account;
  late final current = widget.fund.forAccount(account.id)?.amount ?? '0.00';
  late final limit = kopecks(account.available) + kopecks(current);
  late final total = TextEditingController(
    text: current == '0.00' ? '' : amountText(current),
  );
  @override
  void dispose() {
    total.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (!form.currentState!.validate()) return;
    final amount = decimal(total.text)!,
        delta = kopecks(amount) - kopecks(current);
    final result = await review(
      context,
      delta.isNegative ? 'Освободить деньги?' : 'Закрепить деньги?',
      '${widget.fund.name} · ${account.name}\n${rub(current)} → ${rub(amount)}\nСвободно после изменения ${rub(fromKopecks(limit - kopecks(amount)))}\nБаланс останется ${rub(account.balance)}.',
      delta.isNegative ? 'Освободить' : 'Закрепить',
      (key, _) async {
        await widget.api.allocate(widget.fund, account.id, amount, key);
      },
      onInvalid: showIssues,
    );
    if (mounted) finishReview(context, result);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Закрепление денег')),
    body: Body(
      children: [
        Panel(
          children: [
            Text(widget.fund.name, style: section),
            gap,
            Metric(account.name, rub(account.balance)),
            Metric('Свободно', rub(account.available)),
            Metric('Здесь закреплено', rub(current)),
            const Divider(height: 28),
            const Label('Новый итог на этом счёте'),
            Form(
              key: form,
              onChanged: clearIssues,
              child: AllocationField(
                controller: total,
                limit: limit,
                current: current,
              ),
            ),
            ?fieldHint('amount'),
            ?fieldHint('account_id'),
            if (widget.planned != null)
              TextButton(
                onPressed: () => total.text = amountText(
                  fromKopecks(kopecks(current) + kopecks(widget.planned!)),
                ),
                child: Text('Добавить по плану ${rub(widget.planned!)}'),
              ),
            if (current != '0.00')
              TextButton(
                onPressed: () => total.text = '0',
                child: const Text('Освободить всю сумму'),
              ),
            gap,
            ValueListenableBuilder(
              valueListenable: total,
              builder: (_, v, _) {
                final value = decimal(v.text);
                if (value == null ||
                    value.startsWith('-') ||
                    kopecks(value) > limit) {
                  return const SizedBox.shrink();
                }
                final delta = kopecks(value) - kopecks(current);
                return Column(
                  children: [
                    Metric(
                      delta.isNegative ? 'Освободится' : 'Взнос',
                      rub(fromKopecks(delta.abs())),
                    ),
                    Metric(
                      'Останется свободно',
                      rub(fromKopecks(limit - kopecks(value))),
                      color: pine,
                    ),
                  ],
                );
              },
            ),
          ],
        ),
        gap,
        const Text(
          'Деньги останутся на счёте. Для перемещения между счетами используйте перевод.',
          style: hint,
        ),
        gap,
        Primary('Проверить сумму', save),
      ],
    ),
  );
}
