import 'insight_ui.dart';

String paymentEffect(Advice a) {
  final closing = a.closingAfterPayment;
  if (closing == null) {
    return 'Остаток после платежа неизвестен. Проверьте запас в плане.';
  }
  return 'К концу месяца после платежа останется ${rub(closing)}.';
}

String adviceFigures(Advice a) {
  if (a.burden case final Json change) {
    return [
      for (final key in ['previous', 'current'])
        '${monthName(change[key]['month'])} · ${burdenPercent(change[key])}',
    ].join('\n');
  }
  if (a.kind == 'GOAL') {
    return 'Накоплено · ${rub(a.baseline)}\nЦель · ${rub(a.target)}';
  }
  if (a.kind == 'RESERVE') return 'Взнос в подушку · ${rub(a.target)}';
  if (a.action == 'INFORM') return '${targetName(a)} · ${rub(a.baseline)}';
  return '${targetName(a)} · ${rub(a.baseline)} → ${rub(a.target)}';
}

String burdenPercent(Json m) => m['burden_percent'] == null
    ? 'Нет оценки'
    : '${(m['burden_percent'] as String).replaceAll(".", ",")}%';
String _basis(String source) => switch (source) {
  'ACTUAL' => 'Полученный доход',
  'SCHEDULED' => 'Доход из календаря',
  'ACTUAL_AND_SCHEDULED' => 'Факт и календарь',
  'APPROVED_PLAN' => 'Доход по плану',
  _ => 'Доход',
};

class AdviceAmounts extends StatelessWidget {
  const AdviceAmounts(this.a, {this.compact = false, super.key});
  final Advice a;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final difference = kopecks(a.baseline) - kopecks(a.target);
    final burden = a.burden;
    final goal = a.kind == 'GOAL';
    final inform = a.action == 'INFORM';
    final risk = a.reason == 'SPENDING_ABOVE_PLAN';
    final limit = a.kind == 'BUDGET' || a.kind == 'CATEGORY';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (burden != null) ...[
          for (final key in ['previous', 'current'])
            if (burden[key] case final Json p) ...[
              Metric(monthName(p['month']), burdenPercent(p), color: pine),
              if (!compact) ...[
                Metric('Обязательные платежи', money(p, 'due')),
                Metric(_basis(p['income_source']), money(p, 'income')),
                smallGap,
              ],
            ],
          if (burden['comparable'] != true)
            const Text(
              'Источники дохода различаются. По этим данным нельзя судить о росте или снижении нагрузки.',
              style: hint,
            )
          else
            Text(switch (burden['cause']) {
              'INCOME_CHANGED' => 'Изменился доход при тех же обязательствах.',
              'OBLIGATIONS_CHANGED' =>
                'Изменилась сумма обязательных платежей.',
              _ => 'Изменились доход и обязательные платежи.',
            }, style: hint),
        ] else if (goal) ...[
          Metric('Уже накоплено', rub(a.baseline)),
          Metric('Сумма цели', rub(a.target), color: pine),
          if (!compact && a.action == 'PRIORITIZE_GOAL')
            const Text(
              'Смена приоритета уменьшит нехватку к сроку. Полная сумма цели может остаться недостижимой. Сверьте результат в предложении.',
              style: hint,
            ),
        ] else if (compact)
          Metric(
            targetName(a),
            inform
                ? (a.kind == 'RESERVE' ? rub(a.target) : rub(a.baseline))
                : '${rub(a.baseline)} → ${rub(a.target)}',
          )
        else ...[
          Label(targetName(a)),
          Metric(risk ? 'Уже потрачено' : 'Исходная сумма', rub(a.baseline)),
          Metric(
            risk
                ? 'По утверждённому плану'
                : inform && limit
                ? 'Лимит'
                : 'Ориентир',
            rub(a.target),
            color: pine,
          ),
          if (!inform && difference != BigInt.zero)
            Metric(
              difference.isNegative ? 'Увеличение' : 'Сокращение',
              rub(fromKopecks(difference.abs())),
            ),
          if (risk && difference > BigInt.zero)
            Metric('Сверх плана', rub(fromKopecks(difference)), color: danger),
        ],
        if (a.extraPayment) ...[
          smallGap,
          Text(
            paymentEffect(a),
            style: TextStyle(
              color: a.noSpareCash || a.closingAfterPayment == null
                  ? danger
                  : pine,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (a.noSpareCash && !compact)
            const Text(
              'Свободных денег на непредвиденные расходы не останется. Можно уменьшить платёж и оставить запас.',
              style: hint,
            ),
        ],
        if (a.status == 'ACCEPTED') ...[
          const Divider(color: mist),
          Metric('Факт', rub(a.actual), color: pine),
          if (!compact) ...[
            Metric('Результат', adviceStatus(a)),
            smallGap,
            Text(
              goal
                  ? 'Учитываются закрепления на цель после принятия совета до конца указанного месяца.'
                  : 'Показатель обновляется по фактическим данным за указанный месяц.',
              style: hint,
            ),
          ],
        ],
      ],
    );
  }
}
