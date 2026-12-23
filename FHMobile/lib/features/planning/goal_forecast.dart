import 'package:material_ui/material_ui.dart';

import 'assumptions.dart' show orderLabels;
import 'plan_messages.dart';
import 'planning_ui.dart';

const _statuses = {
  'AHEAD': 'С опережением',
  'ON_TRACK': 'По плану',
  'AT_RISK': 'Есть риск',
  'LATE': 'Отставание',
  'NO_CAPACITY': 'Накопление невозможно',
  'INSUFFICIENT_DATA': 'Недостаточно данных',
  'FUNDED': 'Сумма накоплена',
};

const _explanations = {
  ...messages,
  'TARGET_REACHED': 'Необходимая сумма уже закреплена.',
  'NO_CASH_FLOW_DATA': 'Для расчёта нужны данные об остатках и движении денег.',
  'UNKNOWN_DEBT_TERMS': 'Уточните условия и графики долгов.',
  'INCOMPLETE_PROJECTION': 'Не удалось получить полный расчёт.',
  'NO_RECURRING_SURPLUS':
      'Регулярного свободного остатка для оценки срока пока нет.',
  'NO_FREE_FUNDS':
      'После обязательств и других целей свободных денег не осталось.',
  'CONTRIBUTION_BELOW_REQUIRED':
      'Доступного взноса не хватит, чтобы успеть в срок.',
  'UNCERTAIN_FLOWS': 'Срок зависит от ожидаемых доходов и расходов.',
  'EARLY_COMPLETION': 'При таком темпе сумма накопится раньше срока.',
  'ON_SCHEDULE': 'Текущий темп позволяет успеть в срок.',
  'KNOWN_OBLIGATIONS_ONLY': 'Учтены известные обязательства.',
  'NO_UNSCHEDULED_INCOME': 'Дополнительные доходы не предполагаются.',
  'NO_APPROVED_PLAN': 'Утверждённого плана пока нет.',
  'HISTORY_3M': 'Расходы оценены за три предыдущих месяца.',
  'SCHEDULED_FLOWS': 'Учтены будущие платежи и поступления.',
  'BEYOND_HORIZON':
      'За пределами плана сохранён средний темп взносов из доходов.',
  'NOT_IN_PLAN': 'Этой цели ещё нет в утверждённой версии.',
  'TARGET_AMOUNT_CHANGED': 'Изменилась сумма цели.',
  'TARGET_DATE_CHANGED': 'Изменился срок цели.',
  'PRIORITY_CHANGED': 'Изменился приоритет.',
  'ALLOCATIONS_CHANGED': 'Изменилась сумма накоплений.',
  'DATE_CHANGED': 'Изменилась дата расчёта.',
  'PERIOD_CHANGED': 'Начался новый месяц.',
  'DEBTS_CHANGED': 'Изменились платежи по долгам.',
  'INCOME_CHANGED': 'Изменились доходы.',
  'SPENDING_CHANGED': 'Изменились расходы.',
  'OTHER_GOALS_CHANGED': 'Изменились другие цели.',
  'RESERVE_CHANGED': 'Изменились условия подушки.',
  'BUDGET_CHANGED': 'Изменился бюджет.',
  'CALENDAR_CHANGED': 'Обновились предстоящие платежи и поступления.',
  'BALANCES_CHANGED': 'Изменились остатки на счетах.',
};

class GoalForecast extends StatelessWidget {
  const GoalForecast(
    this.goal, {
    this.names = const {},
    this.preview,
    super.key,
  });
  final Json goal;
  final Map<String, String> names;
  final ValueChanged<Json>? preview;

  @override
  Widget build(BuildContext context) {
    final f = goal['current_forecast'] as Json;
    final comparison = goal['plan_comparison'] as Json?;
    final estimate = goal['plan_projection'] as Json?;
    final status = f['status'];
    final color = switch (status) {
      'FUNDED' || 'ON_TRACK' || 'AHEAD' => pine,
      'INSUFFICIENT_DATA' => muted,
      _ => danger,
    };
    final options = rows(f, 'alternatives');
    final assumptions = codes(f, 'assumptions').toSet().where(
      (code) => code != 'NO_APPROVED_PLAN' && _explanations.containsKey(code),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text('Прогноз цели', style: section),
            StateLabel(_statuses[status] ?? 'Нет оценки', color),
          ],
        ),
        smallGap,
        Text(
          '${displayDate(f['as_of'])} · ${f['source'] == 'LOCAL_WITH_APPROVED_OPTIONS' ? 'С параметрами плана' : 'По текущим данным'}',
          style: hint,
        ),
        gap,
        if (f['target_amount'] != goal['target_amount'] ||
            f['target_date'] != goal['target_date'])
          Metric(
            'Цель в расчёте',
            '${money(f, 'target_amount')} к ${displayDate(f['target_date'])}',
          ),
        Metric('Нужно в месяц', money(f, 'monthly_required')),
        Metric(
          'Доступно в этом месяце',
          moneyValue(f['monthly_available']),
          color: pine,
        ),
        Metric('Ожидаемая дата', projected(f)),
        Metric(
          'Нехватка к сроку',
          moneyValue(f['shortfall']),
          color: f['shortfall'] != null && f['shortfall'] != '0.00'
              ? danger
              : ink,
        ),
        if (_explanations[f['reason']] case final String text) ...[
          smallGap,
          Text(text, style: hint),
        ],
        if (comparison != null) ...[
          const Divider(height: 24),
          Text(
            'План V${comparison['revision']} от ${displayDate(comparison['as_of'])}',
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          if (estimate != null) ...[
            Metric(
              'По плану',
              '${money(estimate, 'target_amount')} к ${displayDate(estimate['target_date'])}',
            ),
            Metric(
              'Взнос первого месяца',
              money(comparison, 'monthly_available'),
            ),
            Metric('Дата по плану', projected(estimate)),
            Metric('Нехватка по плану', money(estimate, 'shortfall')),
          ],
          if (comparison['changed'] == true)
            Text(
              _explanations[comparison['reason']] ??
                  'Условия изменились после утверждения плана.',
              style: hint,
            ),
          if (comparison['month_shift'] case final int shift when shift != 0)
            Text(
              'По текущему прогнозу на ${shift.abs()} мес. ${shift > 0 ? 'позже' : 'раньше'} плана.',
              style: TextStyle(
                color: shift > 0 ? danger : pine,
                fontWeight: FontWeight.w700,
              ),
            ),
        ] else ...[
          smallGap,
          const Text('Утверждённого плана пока нет.', style: hint),
        ],
        if (assumptions.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Допущения расчёта'),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final code in assumptions)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(_explanations[code]!, style: hint),
                ),
            ],
          ),
        if (options.isNotEmpty && preview != null) ...[
          gap,
          const Text('Как приблизиться к цели', style: section),
          for (final option in options)
            _Option(option, goal['id'], names, preview!),
        ],
      ],
    );
  }
}

class _Option extends StatelessWidget {
  const _Option(this.option, this.id, this.names, this.preview);
  final Json option;
  final String id;
  final Map<String, String> names;
  final ValueChanged<Json> preview;
  String date(String? value) =>
      value == null ? 'Нет оценки' : displayDate(value);
  @override
  Widget build(BuildContext context) {
    final proposal = option['proposal'] as Json;
    final settings = proposal['options'] as Json;
    final action = option['action'];
    final target = rows(
      settings,
      'goals',
    ).where((g) => g['goal_id'] == id).firstOrNull;
    final others = rows(option, 'other_goals'),
        obligations = rows(option, 'commitments');
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      title: Text(switch (action) {
        'EXTEND_DEADLINE' => 'Продлить срок',
        'REDUCE_TARGET' => 'Уменьшить сумму',
        'REPRIORITIZE' => 'Изменить приоритеты',
        'ADJUST_CONTRIBUTION' => 'Изменить взносы',
        'INCREASE_SAVINGS' => 'Увеличить доход',
        _ => 'Изменить план',
      }),
      subtitle: Text(
        'До ${date(option['projected_date'])} · ${money(option, 'monthly_required')} в месяц',
        style: hint,
      ),
      children: [
        if (option['additional_monthly_income'] != '0.00')
          Notice(
            'Понадобится дополнительный доход ${money(option, 'additional_monthly_income')} каждый месяц.',
          ),
        if (target?['target_date'] case final String value)
          Metric('Новый срок', displayDate(value)),
        if (target?['target_amount'] case final String value)
          Metric('Новая сумма', rub(value)),
        if (action == 'REPRIORITIZE') ...[
          if (codes(settings, 'order').isNotEmpty)
            Text(
              codes(
                settings,
                'order',
              ).map((code) => orderLabels[code] ?? code).join(' → '),
              style: hint,
            ),
          for (final g in rows(settings, 'goals'))
            if (g['priority'] != null)
              Metric(
                names[g['goal_id']] ?? 'Цель',
                'Приоритет ${g['priority']}',
              ),
        ],
        for (final m in rows(settings, 'overrides'))
          for (final g in rows(m, 'goals').where((g) => g['goal_id'] == id))
            Metric('Взнос · ${monthName(m['month'])}', money(g, 'amount')),
        gap,
        if (others.isEmpty)
          const Text(
            'Сроки и нехватка по другим целям не изменятся.',
            style: hint,
          ),
        for (final other in others) ...[
          Text(
            names[other['goal_id']] ?? 'Другая цель',
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          Metric(
            'Срок',
            '${date(other['before_date'])} → ${date(other['after_date'])}',
          ),
          Metric(
            'Нехватка',
            '${money(other, 'before_shortfall')} → ${money(other, 'after_shortfall')}',
          ),
        ],
        if (obligations.isEmpty)
          const Text(
            'Платежи, подушка и расходы останутся прежними.',
            style: hint,
          ),
        for (final m in obligations) ...[
          const Divider(),
          Text(
            monthName(m['month']),
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          for (final (key, label) in [
            ('minimum_change', 'Обязательные платежи'),
            ('extra_change', 'Досрочное погашение'),
            ('reserve_change', 'Подушка'),
            ('discretionary_change', 'Необязательные расходы'),
          ])
            if (m[key] != '0.00') Metric(label, signedAmount(m[key])),
          Metric('Дефицит', money(m, 'deficit')),
          Metric('Кассовый разрыв', money(m, 'timing_gap')),
        ],
        gap,
        OutlinedButton(
          onPressed: () => preview(proposal),
          child: const Text('Посмотреть расчёт'),
        ),
        smallGap,
      ],
    );
  }
}
