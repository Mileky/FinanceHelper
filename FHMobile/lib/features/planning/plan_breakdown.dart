import 'package:material_ui/material_ui.dart';

import 'amount_sources.dart';
import 'assumptions.dart';
import 'plan_messages.dart';
import 'planning_ui.dart';

String forecast(Json m) => switch (m['forecast_source']) {
  'HISTORY_3M' => 'История операций',
  'ML' => 'Прогноз расходов',
  _ => 'Календарь и графики',
};
String eventSource(Json e) => switch (e['source']) {
  'DEBT_ESTIMATED_MINIMUM' => 'Оценка минимума',
  'DEBT_VERIFIED_CREDITOR' => 'График кредитора',
  'DEBT_CALCULATED' => 'Расчётный график',
  'DEBT_MANUAL' => 'Ручной график',
  'DEBT_ESTIMATED' => 'Оценка платежа',
  _ => e['kind'] == 'DEBT' ? 'График долга' : 'Календарь',
};

String? fundingGap(Json month) {
  final closing = kopecks(month['closing']);
  final target = kopecks(month['protected']);
  final minimum = kopecks(month['min_free']);
  final deficit = kopecks(month['deficit']);
  final lines = <String>[
    if (deficit > BigInt.zero)
      'Не хватит ${money(month, 'deficit')} на платежи.',
    if (minimum > BigInt.zero && closing < minimum)
      'Чтобы ${deficit > BigInt.zero ? "ещё " : ""}сохранить минимум ${money(month, 'min_free')}, нужно ${rub(fromKopecks(minimum - closing))}${deficit > BigInt.zero ? " всего" : " дополнительно"}.',
    if (target > minimum && closing < target)
      'С учётом будущих платежей до нужного остатка не хватает ${rub(fromKopecks(target - closing))}.',
  ];
  return lines.isEmpty ? null : lines.join(' ');
}

class MonthBreakdown extends StatelessWidget {
  const MonthBreakdown(this.plan, this.index, this.categories, {super.key});
  final PlanVersion plan;
  final int index;
  final Map<String, String> categories;
  @override
  Widget build(BuildContext context) {
    final m = plan.months[index], src = rows(plan.input, 'months')[index];
    final manual =
        rows(
          plan.options,
          'overrides',
        ).where((o) => o['month'] == m['month']).firstOrNull ??
        <String, dynamic>{};
    final deficit = m['deficit'] != '0.00', timing = m['timing_gap'] != '0.00';
    String category(Json c) => categories[subject(c)] ?? c['system_code'];
    return Panel(
      children: [
        Text(monthName(m['month']), style: section),
        smallGap,
        if (index == 0)
          const Text('С даты расчёта до конца месяца', style: hint),
        Metric('На начало расчёта', money(m, 'opening')),
        Metric('Доходы', money(m, 'income'), color: pine),
        Metric('Необходимые расходы', money(m, 'essential')),
        Metric('Минимум по долгам', money(m, 'debt_minimum')),
        if (m['charges'] != '0.00')
          Metric('В т. ч. начисления', money(m, 'charges')),
        Metric('Необязательные', money(m, 'discretionary')),
        if (plan.input['reserve']['enabled'] == true)
          Metric('В подушку', money(m, 'reserve')),
        Metric('Досрочно', money(m, 'debt_extra')),
        Metric('На цели', money(m, 'goal_total')),
        for (final g in rows(m, 'goals'))
          Metric(
            '↳ ${plan.goalName(g['goal_id'])}',
            money(g, 'amount'),
            color: pine,
          ),
        const Divider(height: 18),
        if (m['protected'] != '0.00') ...[
          Metric('Нужно оставить', money(m, 'protected')),
          if (kopecks(m['protected']) > kopecks(m['min_free']))
            Text(
              m['min_free'] == '0.00'
                  ? 'Для платежей до следующих поступлений.'
                  : 'С учётом будущих платежей и минимума ${money(m, 'min_free')}.',
              style: hint,
            ),
        ],
        Metric(
          'Будет доступно',
          deficit ? rub('0.00') : money(m, 'closing'),
          color: deficit ? danger : pine,
        ),
        if (deficit) Metric('Итог месяца', money(m, 'closing'), color: danger),
        if (fundingGap(m) case final String explanation)
          Text(explanation, style: const TextStyle(color: danger)),
        if (timing)
          Metric(
            'Нехватка к дате платежа',
            money(m, 'timing_gap'),
            color: danger,
          ),
        if (src['budget'] != null)
          Metric('Бюджет на месяц', money(src, 'budget')),
        if (m['budget_excess'] != '0.00')
          Metric('Сверх бюджета', money(m, 'budget_excess'), color: danger),
        for (final c in rows(m, 'category_excess'))
          Metric(
            'Превышение · ${category(c)}',
            money(c, 'excess'),
            color: danger,
          ),
        ...explain(
          codes(m, 'warnings')
              .where(
                (code) => !const {
                  'MANDATORY_DEFICIT',
                  'MIN_FREE_UNAVAILABLE',
                  'FUTURE_SHORTFALL',
                }.contains(code),
              )
              .toList(),
        ),
        if (codes(m, 'alternatives').isNotEmpty) ...[
          gap,
          const Text(
            'Что можно изменить',
            style: TextStyle(fontWeight: FontWeight.w800),
          ),
          ...explain(codes(m, 'alternatives')),
        ],
        if (rows(m, 'debt_payments').isNotEmpty) DebtProjection(m, categories),
        if (m['amount_sources'] case final Json sources when sources.isNotEmpty)
          AmountSources(m),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('Факты и допущения'),
          subtitle: Text('Основа прогноза · ${forecast(m)}'),
          children: [
            Metric('Получено', money(src, 'actual_income')),
            Metric('Потребление', money(src, 'actual_expenses')),
            Metric('Выплачено по долгам', money(src, 'actual_debt')),
            for (final (key, label) in [
              ('income_estimate', 'Оценка доходов'),
              ('essential_estimate', 'Оценка необходимых'),
              ('discretionary_estimate', 'Оценка прочих расходов'),
            ])
              if (src[key] != null) Metric(label, money(src, key)),
            if (rows(src, 'events').isNotEmpty) ...[
              gap,
              const Label('Исходные события календаря'),
              for (final e in rows(src, 'events'))
                Metric(
                  '${displayDate(e['date'])} · ${eventSource(e)}\n${const {'INCOME': 'Доход', 'ESSENTIAL': 'Обязательный расход', 'DEBT': 'Платёж по долгу', 'DISCRETIONARY': 'Прочий расход'}[e['kind']]}',
                  money(e, 'amount'),
                ),
            ],
            for (final c in rows(src, 'categories')) ...[
              gap,
              Label(category(c)),
              Metric('Лимит', money(c, 'limit')),
              Metric('Потрачено', money(c, 'actual')),
              Metric('Оценка', money(c, 'estimate')),
            ],
            if (manual.isNotEmpty) ...[
              gap,
              const Label('Введено вручную'),
              for (final e in assumptionLabels.entries)
                if (manual[e.key] != null)
                  Metric(e.value, money(manual, e.key)),
              for (final g in rows(manual, 'goals'))
                Metric(plan.goalName(g['goal_id']), money(g, 'amount')),
              for (final c in rows(manual, 'category_caps'))
                Metric(
                  'Лимит · ${categories[c['subject']] ?? c['subject']}',
                  money(c, 'amount'),
                ),
            ],
          ],
        ),
      ],
    );
  }
}

class GoalProjection extends StatelessWidget {
  const GoalProjection(this.plan, this.g, {this.tryOption, super.key});
  final ValueChanged<Json>? tryOption;
  final PlanVersion plan;
  final Json g;
  @override
  Widget build(BuildContext context) {
    final short = g['shortfall'] != '0.00';
    final override = rows(
      plan.options,
      'goals',
    ).where((o) => o['goal_id'] == g['goal_id']).firstOrNull;
    return Panel(
      children: [
        Text(plan.goalName(g['goal_id']), style: section),
        smallGap,
        if (override != null)
          const Text('Параметры изменены только в сценарии.', style: hint),
        if (override?['priority'] != null)
          Metric('Приоритет', '${override!['priority']}'),
        Metric(
          'Цель к ${displayDate(g['target_date'])}',
          money(g, 'target_amount'),
        ),
        Metric('Уже закреплено', money(g, 'allocated')),
        Metric('Нужно в месяц', money(g, 'monthly_required')),
        Metric('К концу плана', money(g, 'projected_amount')),
        Metric('Ожидаемая дата', projected(g), color: short ? danger : pine),
        if (short)
          Metric('Не хватит к сроку', money(g, 'shortfall'), color: danger),
        if (g['status'] == 'OVERDUE')
          const Text('Срок прошёл.', style: TextStyle(color: danger)),
        if (rows(g, 'alternatives').isNotEmpty)
          ExpansionTile(
            title: const Text('Как приблизиться к цели'),
            tilePadding: EdgeInsets.zero,
            children: [
              for (final a in rows(g, 'alternatives')) ...[
                Label(switch (a['action']) {
                  'EXTEND_DEADLINE' => 'Перенести срок',
                  'REDUCE_TARGET' => 'Снизить сумму',
                  'REPRIORITIZE' => 'Изменить приоритеты',
                  'ADJUST_CONTRIBUTION' => 'Изменить заданный взнос',
                  _ => 'Откладывать больше',
                }),
                if (codes(a, 'order').isNotEmpty) ...[
                  const Text('Новый порядок распределения', style: hint),
                  Text(
                    codes(
                      a,
                      'order',
                    ).map((code) => orderLabels[code] ?? code).join(' → '),
                  ),
                  smallGap,
                ],
                for (final p in rows(a, 'priorities'))
                  Metric(
                    'Приоритет · ${plan.goalName(p['goal_id'])}',
                    '${p['priority']}',
                  ),
                for (final c in rows(a, 'contributions'))
                  Metric(
                    monthName(c['month']),
                    '${money(c, "before")} → ${money(c, "after")}',
                  ),
                Metric('Сумма цели', money(a, 'target_amount')),
                if (a['target_date'] != null)
                  Metric('Срок', displayDate(a['target_date'])),
                Metric('Взнос в месяц', money(a, 'monthly_contribution')),
                Metric(
                  'Изменение свободных денег',
                  signedAmount(a['monthly_free_change']),
                ),
                if (tryOption != null && canTryAlternative(a))
                  TextButton(
                    onPressed: () => tryOption!(a),
                    child: const Text('Подставить в расчёт'),
                  ),
                gap,
              ],
              const Text(
                'Проверьте подходящий вариант в новом расчёте. Текущая цель не изменится.',
                style: hint,
              ),
            ],
          ),
      ],
    );
  }
}

bool canTryAlternative(Json a) => switch (a['action']) {
  'EXTEND_DEADLINE' => a['target_date'] != null,
  'REDUCE_TARGET' => kopecks(a['target_amount']) > BigInt.zero,
  'ADJUST_CONTRIBUTION' => rows(a, 'contributions').isNotEmpty,
  'REPRIORITIZE' =>
    codes(a, 'order').isNotEmpty || rows(a, 'priorities').isNotEmpty,
  _ => false,
};

Json withAlternative(Json options, String id, Json a) {
  final goals = {
    for (final g in rows(options, 'goals')) g['goal_id'] as String: {...g},
  };
  void edit(String key, Json changes) {
    goals[key] = {'goal_id': key, ...?goals[key], ...changes};
  }

  if (a['action'] == 'EXTEND_DEADLINE') {
    edit(id, {'target_date': a['target_date']});
  }
  if (a['action'] == 'REDUCE_TARGET') {
    edit(id, {'target_amount': a['target_amount']});
  }
  for (final g in rows(a, 'priorities')) {
    edit(g['goal_id'], {'priority': g['priority']});
  }
  final contributions = {
    for (final c in rows(a, 'contributions')) c['month']: c['after'],
  };
  return {
    ...options,
    if (codes(a, 'order').isNotEmpty) 'order': codes(a, 'order'),
    if (goals.isNotEmpty) 'goals': goals.values.toList(),
    if (contributions.isNotEmpty)
      'overrides': [
        for (final month in rows(options, 'overrides'))
          {
            ...month,
            if (contributions.containsKey(month['month']))
              'goals': [
                for (final g in rows(month, 'goals'))
                  {
                    ...g,
                    if (g['goal_id'] == id)
                      'amount': contributions[month['month']],
                  },
              ],
          },
      ],
  };
}
