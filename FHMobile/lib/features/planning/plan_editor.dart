import 'package:material_ui/material_ui.dart';

import '../../core/network/errors.dart';
import 'assumptions.dart';
import 'goal_contribution.dart';
import 'plan_screen.dart';
import 'planning_ui.dart';

class PlanEditor extends StatefulWidget {
  const PlanEditor(
    this.api,
    this.calendar, {
    this.source,
    this.adjustedOptions,
    this.contributionGoal,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final PlanVersion? source;
  final Json? adjustedOptions;
  final Goal? contributionGoal;
  @override
  State<PlanEditor> createState() => _PlanEditorState();
}

typedef _Basis = ({
  PlanVersion base,
  List<Json> strategies,
  Map<String, String> categories,
  Map<String, String> debts,
});

class _PlanEditorState extends State<PlanEditor> {
  final form = GlobalKey<FormState>();
  late var data = load();
  late final source = widget.source;
  late final name = TextEditingController(text: source?.parameters['name']);
  late final contribution = TextEditingController(
    text: amountText(widget.contributionGoal?.monthly),
  );
  late final floor = TextEditingController(
    text: amountText(source?.options['min_free'] ?? '0.00'),
  );
  late int horizon = source?.horizon ?? 3;
  late String strategy = source?.parameters['debt_scenario_id'] ?? '';
  late final options =
      widget.adjustedOptions ?? source?.options ?? <String, dynamic>{};
  late final order = options['order'] == null
      ? orderLabels.keys.toList()
      : codes(options, 'order').toList();
  final overrides = <String, Json>{}, goals = <String, Json>{};
  String? error;
  bool busy = false, skipped = false;

  Future<_Basis> load() async {
    final api = widget.api;
    final base = await api.previewPlan({
      'options': {'horizon': 12},
    });
    final strategies = await api.acceptedStrategies();
    final categories = {
      for (final c in await api.categories(archived: true)) c.id: c.name,
    };
    final debtIds = {
      for (final d in rows(base.snapshot, 'debts')) d['debt_id'] as String,
      for (final m in rows(options, 'overrides'))
        for (final t in rows(m, 'debt_targets')) t['debt_id'] as String,
    };
    final debtNames = <String, String>{};
    if (debtIds.isNotEmpty) {
      try {
        for (final d in await api.debts()) {
          if (debtIds.contains(d.id)) debtNames[d.id] = d.name;
        }
      } on ApiError catch (_) {}
    }
    final ids = rows(base.input, 'goals').map((g) => g['id']).toSet();
    final months = rows(base.input, 'months');
    for (final o in rows(options, 'goals')) {
      if (ids.contains(o['goal_id'])) {
        goals[o['goal_id']] = {...o}..remove('goal_id');
      } else {
        skipped = true;
      }
    }
    for (final o in rows(options, 'overrides')) {
      final m = months.where((m) => m['month'] == o['month']).firstOrNull;
      if (m == null) {
        skipped = true;
        continue;
      }
      final validCaps = rows(m, 'categories').map(subject).toSet();
      final copy = {...o}..remove('month');
      if (base.input['reserve']['enabled'] != true &&
          copy.remove('reserve') != null) {
        skipped = true;
      }
      for (final (field, key, valid) in [
        ('goals', 'goal_id', ids),
        ('category_caps', 'subject', validCaps),
      ]) {
        final entries = rows(o, field);
        final kept = entries
            .where((item) => valid.contains(item[key]))
            .toList();
        if (kept.length != entries.length) skipped = true;
        if (kept.isEmpty) {
          copy.remove(field);
        } else {
          copy[field] = kept;
        }
      }
      if (copy.isNotEmpty) overrides[o['month']] = copy;
    }
    if (strategy.isNotEmpty && !strategies.any((s) => s['id'] == strategy)) {
      skipped = true;
      strategy = '';
    }
    return (
      base: base,
      strategies: strategies,
      categories: categories,
      debts: {
        for (final (i, id) in debtIds.indexed)
          id: debtNames[id] ?? 'Долг ${i + 1} · ${id.split('-').first}',
      },
    );
  }

  @override
  void dispose() {
    name.dispose();
    floor.dispose();
    contribution.dispose();
    super.dispose();
  }

  Widget monthly(Goal goal, Iterable<Json> months) {
    final period = months.map((m) => m['month'] as String).toList();
    String label(String month) {
      final item = rows(
        overrides[month] ?? {},
        'goals',
      ).where((g) => g['goal_id'] == goal.id).firstOrNull;
      return item == null ? 'По расчёту' : money(item, 'amount');
    }

    void apply(String? amount) {
      setState(() {
        setMonthlyContribution(overrides, period, goal.id, amount);
        error = null;
      });
    }

    return Panel(
      children: [
        Text('Ежемесячный взнос · ${goal.name}', style: section),
        smallGap,
        const Text(
          'Выберите посильный взнос по расчёту или задайте сумму сразу на весь период. Суммы отдельных месяцев можно изменить ниже.',
          style: hint,
        ),
        gap,
        OutlinedButton(
          onPressed: () => apply(null),
          child: const Text('Подбирать автоматически'),
        ),
        gap,
        const Label('Своя сумма на каждый месяц'),
        TextField(
          controller: contribution,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            suffixText: '₽',
            hintText: '0,00',
            errorText:
                decimal(contribution.text) == null ||
                    contribution.text.trim().startsWith('-')
                ? 'Введите неотрицательную сумму с точностью до копеек'
                : null,
          ),
        ),
        TextButton(
          onPressed:
              decimal(contribution.text) == null ||
                  contribution.text.trim().startsWith('-')
              ? null
              : () => apply(decimal(contribution.text)),
          child: const Text('Заполнить все месяцы'),
        ),
        const Divider(),
        for (final month in period) Metric(monthName(month), label(month)),
        smallGap,
        const Text(
          'План ограничит взнос свободными деньгами и остатком до цели. После утверждения в календаре появятся напоминания.',
          style: hint,
        ),
      ],
    );
  }

  Future<void> preview(_Basis data) async {
    if (busy) return;
    if (widget.contributionGoal case final g?
        when !rows(data.base.input, 'goals').any((row) => row['id'] == g.id)) {
      setState(
        () => error =
            'Цель больше недоступна для пополнения. Обновите её карточку.',
      );
      return;
    }
    if (!form.currentState!.validate()) {
      await Scrollable.ensureVisible(form.currentContext!);
      return;
    }
    final months = rows(data.base.input, 'months').take(horizon);
    final input = <String, dynamic>{
      if (name.text.trim().isNotEmpty) 'name': name.text.trim(),
      'parent_id': ?(source?.id ?? source?.parameters['parent_id']),
      if (strategy.isNotEmpty) 'debt_scenario_id': strategy,
      'options': {
        'horizon': horizon,
        'min_free': decimal(floor.text)!,
        'order': order.toList(),
        if (goals.isNotEmpty)
          'goals': [
            for (final e in goals.entries) {'goal_id': e.key, ...e.value},
          ],
        'overrides': [
          for (final m in months)
            if (overrides.containsKey(m['month']))
              {'month': m['month'], ...overrides[m['month']]!},
        ],
      },
    };
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result = await widget.api.previewPlan(input);
      if (!mounted) return;
      final saved = await openPage<PlanVersion>(
        context,
        PlanScreen(widget.api, widget.calendar, result),
      );
      if (saved != null && mounted) Navigator.pop(context, saved);
    } on ApiError catch (e) {
      if (mounted) {
        setState(
          () => error = e.code == 'FINANCE_CONFLICT' && strategy.isNotEmpty
              ? 'Сценарий долгов устарел. Выберите актуальный вариант или расчёт без него.'
              : e.message,
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> adjust(Widget page, Map<String, Json> map, String key) async {
    final v = await openPage<Json>(context, page);
    if (mounted && v != null) {
      setState(() {
        if (v.isEmpty) {
          map.remove(key);
        } else {
          map[key] = v;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        widget.contributionGoal == null ? 'Что, если…' : 'План пополнения',
      ),
    ),
    body: LoadedBody(
      data,
      () => setState(() {
        data = load();
      }),
      (d) {
        final input = d.base.input,
            active = rows(input, 'goals'),
            enabled = input['reserve']['enabled'] == true;
        final months = rows(input, 'months').take(horizon);
        final visible = order.where((k) => k != 'RESERVE' || enabled).toList();
        return AbsorbPointer(
          absorbing: busy,
          child: Body(
            children: [
              if (widget.adjustedOptions != null) ...[
                const Notice(
                  'Подставили изменения для цели. Проверьте параметры и пересчитайте план. Цель и накопления пока не изменились.',
                  error: false,
                ),
                gap,
              ],
              Form(
                key: form,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Panel(
                      children: [
                        ShortTextField(
                          'Название варианта',
                          name,
                          required: false,
                          example: 'Например, отпуск летом',
                        ),
                        gap,
                        const Label('Горизонт плана'),
                        Wrap(
                          spacing: 6,
                          children: [
                            for (final n in [1, 3, 6, 12])
                              ChoiceChip(
                                label: Text('$n мес.'),
                                selected: horizon == n,
                                onSelected: (_) => setState(() => horizon = n),
                              ),
                          ],
                        ),
                        gap,
                        const Label('Оставлять свободными'),
                        AmountField(floor, zero: true),
                        smallGap,
                        const Text(
                          'Минимальный остаток каждый месяц после обязательных расходов и платежей.',
                          style: hint,
                        ),
                      ],
                    ),
                    gap,
                    if (widget.contributionGoal case final goal?
                        when active.any((g) => g['id'] == goal.id)) ...[
                      monthly(goal, months),
                      gap,
                    ],
                    if (skipped) ...[
                      const Notice(
                        'Неактуальные месяцы и недоступные параметры исключены. Проверьте допущения.',
                        error: false,
                      ),
                      gap,
                    ],
                    Panel(
                      children: [
                        const Text('По месяцам', style: section),
                        smallGap,
                        const Text(
                          'В текущем месяце задайте только оставшиеся доходы и расходы. Факт уже учтён в остатке.',
                          style: hint,
                        ),
                        for (final m in months)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(monthName(m['month'])),
                            subtitle: Text(
                              overrides.containsKey(m['month'])
                                  ? 'Есть ручные суммы'
                                  : 'По расчёту',
                            ),
                            trailing: const Icon(
                              Icons.edit_outlined,
                              color: pine,
                            ),
                            onTap: () => adjust(
                              MonthEditor(
                                m,
                                active,
                                enabled,
                                d.categories,
                                overrides[m['month']] ?? {},
                                debts: d.debts,
                              ),
                              overrides,
                              m['month'],
                            ),
                          ),
                      ],
                    ),
                    gap,
                    ExpansionTile(
                      backgroundColor: Colors.white,
                      collapsedBackgroundColor: Colors.white,
                      title: const Text('Приоритеты распределения'),
                      subtitle: const Text('После обязательных платежей'),
                      children: [
                        for (final (i, k) in visible.indexed)
                          ListTile(
                            title: Text('${i + 1}. ${orderLabels[k]}'),
                            trailing: IconButton(
                              tooltip: 'Повысить приоритет',
                              onPressed: i == 0
                                  ? null
                                  : () => setState(() {
                                      order.remove(k);
                                      order.insert(
                                        order.indexOf(visible[i - 1]),
                                        k,
                                      );
                                    }),
                              icon: const Icon(Icons.arrow_upward_rounded),
                            ),
                          ),
                      ],
                    ),
                    if (active.isNotEmpty) ...[
                      gap,
                      ExpansionTile(
                        backgroundColor: Colors.white,
                        collapsedBackgroundColor: Colors.white,
                        title: const Text('Суммы и сроки целей'),
                        children: [
                          for (final g in active)
                            ListTile(
                              title: Text(g['name']),
                              subtitle: Text(
                                goals.containsKey(g['id'])
                                    ? 'Изменено в сценарии'
                                    : '${money(g, 'target_amount')} · ${displayDate(g['target_date'])}',
                              ),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: () => adjust(
                                GoalAssumption(
                                  g,
                                  widget.calendar.today,
                                  goals[g['id']] ?? {},
                                ),
                                goals,
                                g['id'],
                              ),
                            ),
                        ],
                      ),
                    ],
                    if (d.strategies.isNotEmpty) ...[
                      gap,
                      ChoiceField(
                        'Стратегия погашения',
                        {
                          '': 'Без стратегии',
                          for (final s in d.strategies) s['id']: s['name'],
                        },
                        strategy,
                        (s) => setState(() => strategy = s),
                      ),
                    ],
                    gap,
                    const Text(
                      'Расчёт не изменит цели, долги или действующий план.',
                      style: hint,
                    ),
                    gap,
                    if (error != null) ...[Notice(error!), gap],
                    Primary(
                      'Рассчитать план',
                      () => preview(d),
                      busy: busy,
                      icon: Icons.insights,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}
