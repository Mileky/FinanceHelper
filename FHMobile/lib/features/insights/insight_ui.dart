import 'package:intl/intl.dart';
import 'package:timezone/timezone.dart' as tz;

import '../planning/planning_ui.dart';
import '../../core/network/insight_models.dart';

export 'package:material_ui/material_ui.dart';

export '../../core/network/errors.dart';
export '../../core/network/insight_models.dart';
export '../planning/planning_ui.dart';

String whenBuilt(DateTime at, BusinessCalendar calendar) => DateFormat(
  'dd.MM.yyyy · HH:mm',
  'ru',
).format(tz.TZDateTime.from(at, calendar.zone));

String source(String code) => switch (code) {
  'CALENDAR' => 'Календарь',
  'HISTORY' => 'История и календарь',
  'INSUFFICIENT' => 'Мало данных',
  _ => 'Источник не указан',
};

String estimateValue(Json m, bool income) {
  final ok = income ? Outlook.hasIncome(m) : Outlook.hasExpenses(m);
  return ok ? money(m, income ? 'income' : 'expenses') : 'Нет оценки';
}

const reasons = {
  'DEBT_BURDEN_CHANGED':
      'Сравниваем долю обязательных платежей в доходах за два месяца.',
  'DISCRETIONARY_CAPACITY': 'В плане есть необязательные расходы. Можно сравнить вариант с их сокращением.',
  'SPENDING_ABOVE_PLAN': 'Фактические траты превысили запланированную сумму.',
  'MANDATORY_PAYMENTS_AT_RISK':
      'К дате обязательного платежа может не хватить свободных денег.',
  'TOTAL_LIMIT_AT_RISK':
      'Расходы близки к общему лимиту бюджета или превысят его.',
  'CATEGORY_LIMIT_AT_RISK':
      'Расходы в этой категории приблизились к лимиту или превысили его.',
  'RESERVE_BELOW_TARGET': 'Подушка ещё не достигла выбранного размера. В плане есть средства на взнос.',
  'CASH_AFTER_OBLIGATIONS': 'После обязательных платежей остались средства для дополнительного погашения.',
  'GOAL_SHORTFALL': 'При текущих взносах к сроку цели денег может не хватить.',
};
String adviceName(Advice a) => a.loadChange
    ? 'Долговая нагрузка'
    : switch (a.action) {
        'REDUCE_OPTIONAL' => 'Сократить необязательные траты',
        'PROTECT_MINIMUM' => 'Сохранить деньги на обязательный платёж',
        'CAP_OPTIONAL' => 'Уложиться в бюджет',
        'CAP_CATEGORY' => 'Снизить расходы по категории',
        'SAVE_RESERVE' => 'Пополнить подушку',
        'INCREASE_EXTRA' => 'Увеличить досрочный платёж',
        'PRIORITIZE_GOAL' => 'Ускорить накопление на цель',
        _ => switch (a.kind) {
          'BUDGET' => 'Проверить бюджет',
          'CATEGORY' => 'Проверить лимит категории',
          'LIQUIDITY' => 'Проверить ближайшие платежи',
          'RESERVE' => 'Проверить размер подушки',
          'DEBT' => 'Проверить график долга',
          'GOAL' => 'Проверить срок цели',
          _ => 'Проверить расходы',
        },
      };
String adviceStatus(Advice a) => switch (a.outcome ?? a.status) {
  'OPEN' => a.actionable ? 'Предложение' : 'Сигнал',
  'ACCEPTED' || 'IN_PROGRESS' => 'В работе',
  'STALE' => 'Устарело',
  'DISMISSED' => 'Отклонено',
  'MET' => 'Выполнено',
  'PARTIAL' => 'Частично',
  'MISSED' => 'Не выполнено',
  _ => 'В истории',
};
String targetName(Advice a) => switch (a.metric) {
  'CATEGORY_SPENDING' => 'Расходы категории',
  'RESERVE_SAVED' => 'Пополнение подушки',
  'GOAL_SAVED' => 'Накопления на цель',
  'DEBT_PAYMENTS' => 'Выплаты по долгам',
  _ => 'Расходы за месяц',
};
