import 'package:material_ui/material_ui.dart';

import '../../core/network/errors.dart';
import 'plan_messages.dart';
import 'planning_ui.dart';

class PlanReport extends StatefulWidget {
  const PlanReport(this.api, this.plan, {this.other, super.key})
    : sourceId = null;
  const PlanReport.fromSource(this.api, this.plan, this.sourceId, {super.key})
    : other = null;
  final String? sourceId;
  final FinanceApi api;
  final PlanVersion plan;
  final PlanVersion? other;
  @override
  State<PlanReport> createState() => _PlanReportState();
}

class _PlanReportState extends State<PlanReport> {
  late var data = load();
  final debtNames = <String, String>{};
  final categoryNames = <String, String>{};
  bool get execution => widget.other == null && widget.sourceId == null;
  Future<Json> load() async {
    final v = widget.plan, w = widget.other;
    if (execution) return widget.api.planProgress(v.id!);
    final result = w != null
        ? await widget.api.comparePlans(v, w)
        : await widget.api.compareVersions(widget.sourceId!, v.id!);
    final payoffs = rows(result, 'debt_payoffs');
    if (payoffs.isNotEmpty) {
      try {
        for (final d in await widget.api.debts()) {
          debtNames[d.id] = d.name;
        }
      } on ApiError catch (_) {}
    }
    if (['left', 'right'].any(
      (side) => rows(
        result[side]['snapshot']['input'],
        'months',
      ).any((m) => rows(m, 'categories').isNotEmpty),
    )) {
      try {
        for (final c in await widget.api.categories(archived: true)) {
          categoryNames[c.id] = c.name;
        }
      } on ApiError catch (_) {}
    }
    return result;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(execution ? 'План и факт' : 'Сравнение вариантов'),
    ),
    body: LoadedBody(
      data,
      () => setState(() {
        data = load();
      }),
      execution ? progress : compare,
    ),
  );
  Widget progress(Json result) => Body(
    children: [
      Text('${widget.plan.name} · V${widget.plan.revision}', style: section),
      smallGap,
      Text(
        'На ${displayDate(result['as_of'])}. Доходы и расходы даны за весь месяц, взносы на накопления — с момента утверждения.',
        style: hint,
      ),
      gap,
      for (final m in rows(result, 'months')) ...[
        _Execution(m, result['as_of']),
        gap,
      ],
    ],
  );
  Widget summary(PlanVersion v, String side) {
    final warnings = codes(v.result, 'warnings');
    final peak = v.peakDeficitMonth;
    return Panel(
      children: [
        Text('$side · ${v.name}', style: section),
        Text(
          '${versionLabel(v)} · ${displayDate(v.input['as_of'])}',
          style: hint,
        ),
        Metric('Остаток', rub(v.closing)),
        Metric(
          peak != null
              ? 'Пик дефицита · ${monthName(peak["month"])}'
              : 'Пик дефицита',
          rub(v.deficit),
          color: v.deficit == '0.00' ? pine : danger,
        ),
        for (final g in v.goals)
          Metric(
            v.goalName(g['goal_id']),
            projected(g),
            color: g['shortfall'] == '0.00' ? pine : danger,
          ),
        ...explain(warnings),
      ],
    );
  }

  List<Widget> _budgetChanges(PlanVersion a, PlanVersion b) {
    final prior = {for (final m in rows(a.input, 'months')) m['month']: m};
    Map<String, String> limits(Json month) => {
      for (final c in rows(month, 'categories'))
        subject(c): c['limit'] as String,
    };
    String display(String? amount) =>
        amount == null ? 'Без лимита' : rub(amount);
    final panels = <Widget>[];
    for (final m in rows(b.input, 'months')) {
      final old = prior[m['month']];
      if (old == null) continue;
      final before = limits(old), after = limits(m);
      final diffs = <Widget>[
        if (old['budget'] != m['budget'])
          Metric(
            'Общий лимит',
            '${display(old['budget'])} → ${display(m['budget'])}',
          ),
        for (final id in {...before.keys, ...after.keys})
          if (before[id] != after[id])
            Metric(
              categoryNames[id] ?? 'Категория',
              '${display(before[id])} → ${display(after[id])}',
            ),
      ];
      if (diffs.isEmpty) continue;
      final projected = b.months
          .where((r) => r['month'] == m['month'])
          .firstOrNull;
      panels.addAll([
        Panel(
          color: mist,
          children: [
            Text('Бюджет · ${monthName(m['month'])}', style: section),
            smallGap,
            const Text('Лимиты в вариантах А → Б', style: hint),
            ...diffs,
            if (projected != null &&
                projected['budget_excess'] != null &&
                projected['budget_excess'] != '0.00')
              Metric(
                'Сверх лимита до распределения',
                money(projected, 'budget_excess'),
                color: danger,
              ),
          ],
        ),
        gap,
      ]);
    }
    return panels;
  }

  Widget compare(Json result) {
    final left = PlanVersion.fromJson(result['left']),
        right = PlanVersion.fromJson(result['right']);
    return Body(
      children: [
        if (result['same_basis'] != true) ...[
          const Notice(
            'Исходные данные или версия расчёта различаются. Это влияет на сравнение.',
            error: false,
          ),
          gap,
        ],
        ..._budgetChanges(left, right),
        summary(left, 'А'),
        gap,
        summary(right, 'Б'),
        gap,
        if (rows(result, 'debt_payoffs').isNotEmpty) ...[
          const Text('Когда закроются долги', style: section),
          smallGap,
          const Text(
            'Расчёт по платежам каждого варианта в пределах его срока.',
            style: hint,
          ),
          gap,
          for (final (i, p) in rows(result, 'debt_payoffs').indexed) ...[
            PayoffComparison(debtNames[p['debt_id']] ?? 'Долг ${i + 1}', p),
            gap,
          ],
        ] else if (rows(left.snapshot, 'debts').isNotEmpty ||
            rows(right.snapshot, 'debts').isNotEmpty) ...[
          const Text(
            'Для этих версий нет оценки срока погашения.',
            style: hint,
          ),
          gap,
        ],
        const Text('Разница Б − А', style: section),
        smallGap,
        if (rows(result, 'changes').isEmpty)
          const Text('Нет общих месяцев.', style: hint),
        for (final m in rows(result, 'changes')) ...[
          Panel(
            children: [
              Text(monthName(m['month']), style: section),
              smallGap,
              for (final e in const {
                'income': 'Доходы',
                'consumption': 'Потребление',
                'debt_payments': 'Платежи по долгам',
                'reserve': 'Подушка',
                'goals': 'Цели',
                'closing': 'Свободно',
                'deficit': 'Дефицит',
              }.entries)
                Metric(e.value, signedAmount(m[e.key])),
            ],
          ),
          gap,
        ],
      ],
    );
  }
}

class _Execution extends StatelessWidget {
  const _Execution(this.row, this.asOf);
  final Json row;
  final String asOf;

  @override
  Widget build(BuildContext context) {
    final month = row['month'] as String;
    final order = month.compareTo(asOf.substring(0, 7));
    final status =
        row['period_status'] ??
        (order > 0
            ? 'NOT_STARTED'
            : order == 0
            ? 'IN_PROGRESS'
            : 'CLOSED');
    final future = status == 'NOT_STARTED';
    final ongoing = status == 'IN_PROGRESS';
    final reasons = codes(row, 'reasons').where((r) => r != status);
    return Panel(
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Text(monthName(month), style: section),
            StateLabel(
              future
                  ? 'Впереди'
                  : ongoing
                  ? 'В процессе'
                  : 'Завершён',
              future ? muted : pine,
            ),
          ],
        ),
        smallGap,
        Text(
          future
              ? 'Месяц пока не начался. Показаны плановые суммы.'
              : ongoing
              ? 'Месяц ещё не завершён. Сравниваем текущий факт с планом на весь месяц.'
              : 'Разница за месяц · факт минус план.',
          style: hint,
        ),
        for (final (label, p, f) in [
          ('Доходы', 'planned_income', 'income'),
          ('Потребление', 'planned_consumption', 'consumption'),
          ('Долги', 'planned_debt', 'debt_payments'),
          ('Цели', 'planned_goals', 'goals'),
          ('Подушка', 'planned_reserve', 'reserve'),
        ]) ...[
          const Divider(height: 22, color: mist),
          if (future)
            Metric(label, money(row, p))
          else ...[
            Metric('$label · факт', money(row, f)),
            Metric('План', money(row, p)),
            if (row[f] != row[p])
              Metric(
                'Отклонение',
                signedDifference(row[f], row[p]),
                color: pine,
              ),
          ],
        ],
        if (!future && reasons.isNotEmpty) ...[
          gap,
          const Label('Что изменилось'),
          ...explain(reasons),
        ],
      ],
    );
  }
}

class PayoffComparison extends StatelessWidget {
  const PayoffComparison(
    this.name,
    this.data, {
    this.againstCurrent = false,
    super.key,
  });
  final bool againstCurrent;
  final String name;
  final Json data;

  String estimate(Json e) => e['month'] != null
      ? monthName(e['month'])
      : switch (e['unavailable_reason']) {
          'BEYOND_HORIZON' => 'За пределами плана',
          'NOT_IN_PLAN' => 'Нет в этом варианте',
          'UNKNOWN_MINIMUM' => 'Неизвестен минимум',
          'UNKNOWN_ALLOCATION' => 'Нет разбивки платежа',
          'NO_BALANCE' => 'Нет остатка долга',
          _ => 'Нет данных о платежах',
        };
  int index(String value) {
    final m = DateTime.parse('$value-01');
    return m.year * 12 + m.month;
  }

  @override
  Widget build(BuildContext context) {
    final a = data['left'] as Json, b = data['right'] as Json;
    final delta = a['month'] != null && b['month'] != null
        ? index(b['month']) - index(a['month'])
        : null;
    return Panel(
      children: [
        Text(name, style: section),
        smallGap,
        Metric(againstCurrent ? 'Сейчас' : 'Вариант А', estimate(a)),
        Metric(againstCurrent ? 'По предложению' : 'Вариант Б', estimate(b)),
        if (delta != null) ...[
          const Divider(color: mist),
          Text(
            delta == 0
                ? 'Срок не изменится'
                : '${againstCurrent ? 'Погашение' : 'В варианте Б'} на ${delta.abs()} мес. ${delta < 0 ? "раньше" : "позже"}',
            style: TextStyle(
              color: delta > 0 ? danger : pine,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ],
    );
  }
}
