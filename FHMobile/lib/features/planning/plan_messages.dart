import 'package:material_ui/material_ui.dart';

import 'planning_ui.dart';

const messages = {
  'INCOME_BELOW_PLAN': 'Доход ниже плана.',
  'INCOME_ABOVE_PLAN': 'Поступило больше, чем предусмотрено планом.',
  'SPENDING_SAVED': 'За месяц потрачено меньше, чем запланировано.',
  'SPENDING_BELOW_PLAN':
      'Расходы пока ниже плана. Итог будет известен в конце месяца.',
  'DEBT_ABOVE_PLAN': 'По долгам выплачено больше, чем предусмотрено планом.',
  'RESERVE_ABOVE_PLAN': 'В подушку направлено больше, чем запланировано.',
  'GOALS_ABOVE_PLAN': 'Взносы на цели выше плана.',
  'REVIEW_DEBT_TERMS': 'Условия долга изменились. Проверьте ставки и график.',
  'MINIMUM_BELOW_CHARGES': 'Минимальный платёж не покрывает начисления.',
  'SPENDING_ABOVE_PLAN': 'Потребление превысило план.',
  'DEBT_BELOW_PLAN': 'По долгам внесено меньше, чем запланировано.',
  'RESERVE_BELOW_PLAN': 'В подушку направлено меньше, чем запланировано.',
  'GOALS_BELOW_PLAN': 'Взносы на цели ниже плана.',
  'IN_PROGRESS': 'Месяц ещё не завершён.',
  'NOT_STARTED': 'Месяц пока не начался.',
  'MANUAL_OVERRIDE': 'В расчёте есть ручные суммы.',
  'EXTRAPOLATED': 'Оценка на дальний срок. Фактические суммы могут отличаться.',
  'GOAL_PROJECTION_EXTRAPOLATED':
      'Срок цели за пределами плана оценён по темпу накопления.',
  'DEBT_SCENARIO_ADJUSTED':
      'Доплаты изменились. Для уточнения срока пересчитайте стратегию долгов.',
  'GOAL_SHORTFALL': 'Не все цели достижимы в срок.',
  'GOAL_CONTRIBUTION_CAPPED': 'Взнос на цель ограничен свободными средствами.',
  'RESERVE_CAPPED': 'Взнос в подушку уменьшен из-за нехватки денег.',
  'DISCRETIONARY_CAPPED': 'Необязательные расходы ограничены.',
  'DEBT_EXTRA_CAPPED': 'Досрочный взнос ограничен.',
  'PAST_INCOME_EXCLUDED': 'Пропущенные поступления исключены.',
  'INCOME_BELOW_SCHEDULE': 'Доход указан ниже суммы в календаре.',
  'MANDATORY_EXPENSE_PROTECTED':
      'Расходы по обязательствам сохранены, хотя указана меньшая сумма.',
  'BUDGET_EXCEEDED': 'Потребление превысит бюджет.',
  'CATEGORY_LIMIT_EXCEEDED': 'Есть превышение по категориям.',
  'FUTURE_SHORTFALL': 'Будущие обязательства могут остаться без покрытия.',
  'INCOMPLETE_EXPENSE_FORECAST':
      'Недостаточно данных для оценки расходов. Уточните суммы вручную.',
  'FORECAST_UNAVAILABLE': 'Прогноз недоступен. Проверьте источник оценки.',
  'UNKNOWN_DEBT_MINIMUM': 'По части долгов неизвестен минимальный платёж.',
  'UNKNOWN_DEBT_ALLOCATION': 'Состав части платежей неизвестен.',
  'DEBT_ESTIMATED_MINIMUM': 'Минимальный платёж по долгу оценочный.',
  'REPEATED_MONTHLY_MINIMUM':
      'Минимум без даты учтён в расчёте. Для напоминания укажите график долга.',
  'MIN_FREE_UNAVAILABLE': 'Оставить заданный минимум не получится.',
  'MANDATORY_DEFICIT': 'Остатка и поступлений не хватает на обязательные расходы и минимальные платежи.',
  'TIMING_GAP': 'Деньги могут закончиться до следующего дохода.',
  'REVIEW_INCOME': 'Проверьте суммы и даты поступлений.',
  'REVIEW_ESSENTIAL_COSTS': 'Уточните необходимые расходы. Минимальные платежи по долгам сохраняются.',
  'REVIEW_PAYMENT_DATES': 'Сверьте даты платежей и поступлений в календаре.',
  'REVIEW_GOAL_PRIORITIES': 'Измените приоритеты или сроки целей.',
  'REDUCE_DEBT_EXTRA': 'Уменьшите досрочные взносы.',
  'REDUCE_DISCRETIONARY': 'Сократите необязательные расходы.',
};
List<Widget> explain(Iterable<String> items) => [
  for (final code in items.toSet())
    Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(messages[code] ?? 'Условие расчёта · $code', style: hint),
    ),
];
String projected(Json g) => g['projected_date'] == null
    ? 'Срок неизвестен'
    : displayDate(g['projected_date']);
