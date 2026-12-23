part of 'debt_scenarios.dart';

class _PlanResource extends StatelessWidget {
  const _PlanResource(this.resource);
  final Json resource;
  @override
  Widget build(BuildContext context) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    title: Text('Расчёт по плану V${resource["revision"]}', style: section),
    subtitle: const Text('Откуда взялись суммы по месяцам', style: hint),
    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text(
        'Свободные деньги учитываются один раз. Нужный остаток учитывает платежи до следующих поступлений. Доступную сумму проверьте в плане.',
        style: hint,
      ),
      for (final m in rows(resource, 'months')) ...[
        gap,
        Text(monthName(m['month']), style: section),
        for (final (key, label) in [
          ('opening', 'На начало'),
          ('income', 'Доходы'),
          ('essential', 'Необходимые расходы'),
          ('discretionary', 'Необязательные расходы'),
          ('reserve', 'В подушку'),
          ('goals', 'На цели'),
          ('other_debts', 'Остальные долги'),
          ('protected', 'Нужно оставить'),
        ])
          if (m[key] != null) ...[
            Metric(label, rub(m[key])),
            if (m['amount_sources']?[key == 'goals' ? 'goal_total' : key]
                case final String code)
              Text(amountOrigin(code), style: hint),
          ],
        const Divider(color: mist),
        Metric('Обязательные платежи', rub(m['minimum'])),
        Metric('Доплата по плану', rub(m['planned_extra'])),
        Metric('Свободно сверх плана', rub(m['free'])),
        Metric('На выбранные долги', rub(m['available']), color: pine),
      ],
      gap,
    ],
  );
}
