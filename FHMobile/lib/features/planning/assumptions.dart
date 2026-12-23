import 'package:material_ui/material_ui.dart';

import '../../core/ui/date_field.dart';
import 'planning_ui.dart';

const orderLabels = {
  'RESERVE': 'Подушка',
  'DEBT_EXTRA': 'Досрочное погашение',
  'GOALS': 'Цели',
  'DISCRETIONARY': 'Необязательные расходы',
};
const assumptionLabels = {
  'income': 'Доходы',
  'essential': 'Необходимые расходы',
  'discretionary': 'Необязательные расходы',
  'reserve': 'В подушку',
  'debt_extra': 'Досрочное погашение',
  'min_free': 'Свободный минимум',
};

class MonthEditor extends StatefulWidget {
  const MonthEditor(
    this.month,
    this.goals,
    this.reserve,
    this.categories,
    this.initial, {
    this.debts = const {},
    super.key,
  });
  final Json month, initial;
  final List<Json> goals;
  final bool reserve;
  final Map<String, String> categories, debts;
  @override
  State<MonthEditor> createState() => _MonthEditorState();
}

class _MonthEditorState extends State<MonthEditor> {
  final form = GlobalKey<FormState>();
  late final fields = <String, TextEditingController>{
    for (final key in assumptionLabels.keys)
      if (widget.reserve || key != 'reserve')
        key: TextEditingController(text: amountText(widget.initial[key])),
  };
  Map<String, TextEditingController> amounts(
    String field,
    String id,
    Iterable<String> keys,
  ) => {
    for (final key in keys)
      key: TextEditingController(
        text: amountText(
          rows(
            widget.initial,
            field,
          ).where((r) => r[id] == key).firstOrNull?['amount'],
        ),
      ),
  };
  late final goals = amounts(
    'goals',
    'goal_id',
    widget.goals.map((g) => g['id'] as String),
  );
  late final targets = amounts('debt_targets', 'debt_id', widget.debts.keys);
  late bool manualTargets = rows(widget.initial, 'debt_targets').isNotEmpty;
  String? targetError;
  late final caps = amounts(
    'category_caps',
    'subject',
    rows(widget.month, 'categories').map(subject),
  );
  @override
  void dispose() {
    for (final c in [
      ...fields.values,
      ...goals.values,
      ...caps.values,
      ...targets.values,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Widget field(String label, TextEditingController c) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Label(label),
        TextFormField(
          controller: c,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
            hintText: 'По расчёту',
            suffixText: '₽',
          ),
          validator: (v) => v!.trim().isEmpty
              ? null
              : (decimal(v)?.startsWith('-') ?? true)
              ? 'Введите сумму от нуля'
              : null,
        ),
      ],
    ),
  );
  void save() {
    if (!form.currentState!.validate()) return;
    List<Json> list(Map<String, TextEditingController> items, String id) => [
      for (final e in items.entries)
        if (e.value.text.trim().isNotEmpty)
          {id: e.key, 'amount': decimal(e.value.text)!},
    ];
    final g = list(goals, 'goal_id'), c = list(caps, 'subject');
    final selected = manualTargets ? list(targets, 'debt_id') : const <Json>[];
    if (manualTargets) {
      final extra = decimal(fields['debt_extra']!.text);
      final total = selected.fold(
        BigInt.zero,
        (sum, t) => sum + kopecks(t['amount']),
      );
      if (selected.isEmpty ||
          selected.any((t) => t['amount'] == '0.00') ||
          extra == null ||
          total != kopecks(extra)) {
        setState(
          () => targetError =
              'Распределено ${rub(fromKopecks(total))}. Укажите положительные суммы в пределах общей доплаты. Их сумма должна совпасть с полем «Досрочное погашение». Ненужные поля оставьте пустыми.',
        );
        return;
      }
    }
    Navigator.pop<Json>(context, {
      if (selected.isNotEmpty) 'debt_targets': selected,
      for (final e in fields.entries)
        if (e.value.text.trim().isNotEmpty) e.key: decimal(e.value.text)!,
      if (g.isNotEmpty) 'goals': g,
      if (c.isNotEmpty) 'category_caps': c,
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(monthName(widget.month['month']))),
    body: Body(
      children: [
        Form(
          key: form,
          onChanged: () {
            if (targetError != null) setState(() => targetError = null);
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Пустое поле оставляет расчёт системы. Ноль задаёт сумму явно. Обязательные платежи по долгам сохранятся.',
                style: hint,
              ),
              gap,
              Panel(
                children: [
                  for (final e in fields.entries)
                    field(assumptionLabels[e.key]!, e.value),
                ],
              ),
              if (targets.isNotEmpty) ...[
                gap,
                Panel(
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Распределить доплату по долгам'),
                      value: manualTargets,
                      onChanged: (v) => setState(() {
                        manualTargets = v;
                        targetError = null;
                      }),
                    ),
                    if (manualTargets) ...[
                      const Text(
                        'Разделите сумму из поля «Досрочное погашение». Для долгов без доплаты оставьте поля пустыми. Лимиты договора проверяются при пересчёте.',
                        style: hint,
                      ),
                      for (final t in targets.entries)
                        field(widget.debts[t.key]!, t.value),
                      if (targetError != null) Notice(targetError!),
                    ] else
                      const Text(
                        'Распределение рассчитает приложение.',
                        style: hint,
                      ),
                  ],
                ),
              ],
              if (goals.isNotEmpty) ...[
                gap,
                Panel(
                  children: [
                    const Text('Взносы на цели', style: section),
                    for (final g in widget.goals)
                      field(g['name'], goals[g['id']]!),
                  ],
                ),
              ],
              if (caps.isNotEmpty) ...[
                gap,
                Panel(
                  children: [
                    const Text('Лимиты в сценарии', style: section),
                    smallGap,
                    const Text(
                      'На весь месяц. Утверждённый бюджет не изменится.',
                      style: hint,
                    ),
                    for (final e in caps.entries)
                      field(widget.categories[e.key] ?? e.key, e.value),
                  ],
                ),
              ],
              gap,
              Primary('Применить к расчёту', save),
              TextButton(
                onPressed: () =>
                    Navigator.pop<Json>(context, <String, dynamic>{}),
                child: const Text('Сбросить месяц'),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class GoalAssumption extends StatefulWidget {
  const GoalAssumption(this.goal, this.today, this.initial, {super.key});
  final Json goal, initial;
  final DateTime today;
  @override
  State<GoalAssumption> createState() => _GoalAssumptionState();
}

class _GoalAssumptionState extends State<GoalAssumption> {
  final form = GlobalKey<FormState>();
  late final g = {...widget.goal, ...widget.initial};
  late final amount = TextEditingController(
    text: amountText(g['target_amount']),
  );
  late final priority = TextEditingController(text: '${g['priority']}');
  late DateTime date = DateTime.parse(g['target_date']);
  @override
  void dispose() {
    amount.dispose();
    priority.dispose();
    super.dispose();
  }

  void apply() {
    if (!form.currentState!.validate()) return;
    final values = {
      'target_date': isoDay(date),
      'target_amount': decimal(amount.text)!,
      'priority': int.parse(priority.text.trim()),
    };
    Navigator.pop<Json>(context, {
      for (final e in values.entries)
        if (widget.goal[e.key] != e.value) e.key: e.value,
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(g['name'])),
    body: Body(
      children: [
        Form(
          key: form,
          child: Panel(
            children: [
              const Text(
                'Только для сценария. Исходная цель и закреплённые за ней деньги сохранятся.',
                style: hint,
              ),
              gap,
              const Label('Сумма цели'),
              AmountField(amount),
              gap,
              const Label('Новый срок'),
              DateField(
                date,
                (d) => setState(() => date = d),
                today: widget.today,
                last: DateTime(9999, 12, 31),
              ),
              gap,
              PriorityField(priority),
            ],
          ),
        ),
        gap,
        Primary('Применить к расчёту', apply),
        TextButton(
          onPressed: () => Navigator.pop<Json>(context, <String, dynamic>{}),
          child: const Text('Вернуть параметры цели'),
        ),
      ],
    ),
  );
}
