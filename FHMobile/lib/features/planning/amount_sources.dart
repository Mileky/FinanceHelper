import 'package:material_ui/material_ui.dart';

import 'planning_ui.dart';

String amountOrigin(String? code) => switch (code) {
  'FACT' => 'Фактический остаток',
  'MANUAL' => 'Введено вручную',
  'SCHEDULE' || 'SCHEDULE_ONLY' => 'Календарь и графики',
  'PLAN' => 'Распределение по плану',
  'HISTORY_3M' => 'История за 3 месяца',
  'CALCULATED' => 'Расчёт',
  'MIXED' => 'Несколько источников',
  'DEBT_SCENARIO' => 'Стратегия погашения',
  'NONE' => 'Нет исходной оценки',
  'ML' => 'Прогноз расходов',
  _ => 'Источник не указан',
};

class AmountSources extends StatelessWidget {
  const AmountSources(this.month, {super.key});
  final Json month;
  static const labels = {
    'opening': 'Остаток на начало',
    'income': 'Доходы',
    'essential': 'Необходимые расходы',
    'discretionary': 'Необязательные расходы',
    'debt_minimum': 'Минимумы по долгам',
    'charges': 'Из них начисления',
    'debt_extra': 'Досрочное погашение',
    'goal_total': 'На цели',
    'reserve': 'В подушку',
    'min_free': 'Свободный минимум',
    'protected': 'Нужно оставить',
    'minimum_opening': 'Нужно на начало месяца',
    'closing': 'Итог месяца',
    'deficit': 'Дефицит',
    'timing_gap': 'Нехватка к дате платежа',
    'budget_excess': 'Сверх бюджета',
  };

  @override
  Widget build(BuildContext context) {
    final sources = month['amount_sources'] as Json;
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      title: const Text('Откуда взялись суммы'),
      subtitle: const Text(
        'Источники и ограничения по каждой статье',
        style: hint,
      ),
      children: [
        const Text(
          'Показываем итог после распределения. Запланированные события учтены при расчёте. Прибавлять их к итогу повторно не нужно.',
          style: hint,
        ),
        for (final e in labels.entries)
          if (sources[e.key] case final Json src
              when month[e.key] != null &&
                  (month[e.key] != '0.00' ||
                      src['requested'] != null ||
                      src['scheduled'] != null ||
                      src['source'] == 'MANUAL' ||
                      const {
                        'opening',
                        'income',
                        'essential',
                        'discretionary',
                        'closing',
                      }.contains(e.key))) ...[
            const Divider(color: mist, height: 20),
            Metric(e.value, money(month, e.key)),
            Text(amountOrigin(src['source'])),
            if (src['scheduled'] != null)
              Metric('По календарю и графикам', money(src, 'scheduled')),
            if (src['requested'] != null)
              Metric('До ограничений', money(src, 'requested')),
          ],
        gap,
      ],
    );
  }
}

class DebtProjection extends StatelessWidget {
  const DebtProjection(this.month, this.names, {super.key});
  final Json month;
  final Map<String, String> names;
  @override
  Widget build(BuildContext context) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    title: const Text('Платежи и остатки долгов'),
    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text(
        'Расчёт с учётом доплат в этом варианте. Начисления уже входят в платежи.',
        style: hint,
      ),
      for (final (i, p) in rows(month, 'debt_payments').indexed) ...[
        gap,
        Label(names[p['debt_id']] ?? 'Долг ${i + 1}'),
        Metric('Обязательные платежи', money(p, 'minimum')),
        Metric('Досрочно', money(p, 'extra')),
        if (p['charges'] != '0.00')
          Metric('Из них начисления', money(p, 'charges')),
        Metric('Остаток долга', money(p, 'balance'), color: pine),
      ],
      gap,
    ],
  );
}
