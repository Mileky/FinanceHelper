import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/debt_models.dart';
import '../../core/network/models.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import '../calendar/calendar_ui.dart' show amberInk;
import '../form_widgets.dart';

export '../form_widgets.dart';

const kinds = {
  'CONSUMER': 'Потребительский кредит',
  'MORTGAGE': 'Ипотека',
  'AUTO': 'Автокредит',
  'CARD': 'Кредитная карта',
  'PERSONAL': 'Личный долг',
  'INSTALLMENT': 'Рассрочка',
  'OTHER': 'Другой долг',
};
const methods = {
  'ANNUITY': 'Аннуитетный',
  'DIFFERENTIATED': 'Дифференцированный',
  'MANUAL': 'Без расчёта',
};
const sourcesOfDebt = {
  'CALCULATED': 'Расчётный график',
  'ESTIMATED': 'Оценка',
  'VERIFIED_CREDITOR': 'Подтверждено кредитором',
  'MANUAL': 'Ручной график',
  'EARLY': 'Досрочное погашение',
  'USER': 'По данным пользователя',
  'STATEMENT': 'Выписка',
  'UNKNOWN': 'Нет данных',
};
const components = {
  'principal': 'Основной долг',
  'interest': 'Проценты',
  'fees': 'Комиссии',
  'penalties': 'Штрафы и пени',
};
const options = {'SHORTEN': 'Сократить срок', 'LOWER': 'Уменьшить платёж'};
const noticeText = {
  'NO_SCHEDULE': 'График пока не задан.',
  'UNKNOWN_ALLOCATION': 'Состав платежа неизвестен. Сверьте его с кредитором.',
  'ESTIMATED_ALLOCATION': 'Есть платежи с расчётной разбивкой.',
  'CREDIT_LIMIT_EXCEEDED': 'Лимит карты превышен.',
  'BALANCE_RECONCILED': 'Остаток уточнён при сверке.',
  'OVERDUE': 'Есть просроченные взносы.',
  'UNKNOWN_GRACE': 'Нет данных о льготном периоде.',
  'VERIFY_FINAL_BALANCE': 'Сверьте итоговый остаток с кредитором.',
  'REVIEW_SCHEDULE_WITH_CREDITOR': 'Сравните оценку с обновлённым графиком кредитора. Текущие даты сохранены.',
  'AWAITING_CREDITOR_SCHEDULE':
      'График сохранён до получения новых данных кредитора.',
  'CREDITOR_SCHEDULE_RETAINED':
      'Подтверждённый график кредитора остаётся действующим.',
  'LINKED_INSTALLMENT_RETAINED': 'График сохранён из-за привязанных оплат.',
  'PRIOR_INSTALLMENTS_ASSUMED_PAID':
      'Расчёт предполагает своевременную оплату предыдущих взносов.',
  'UNKNOWN_RATE_EXCLUDED': 'Неизвестные ставки исключены.',
  'UNKNOWN_MINIMUM': 'По части долгов неизвестен минимум.',
  'GRACE_NOT_COVERED': 'Льготный платёж не покрыт в срок.',
  'GRACE_NOT_GUARANTEED': 'Сохранение льготы не гарантировано.',
  'INSUFFICIENT_FOR_MINIMUM': 'Средств на минимальные платежи недостаточно.',
  'MINIMUM_BELOW_CHARGES': 'Минимум меньше начислений.',
  'EXTRA_CAPPED': 'Доплата ограничена доступной суммой.',
  'EXTRA_RESTRICTED': 'Есть ограничения на досрочную оплату.',
  'PROTECTED_PAYMENTS_AT_RISK': 'Свободных средств недостаточно для защиты обязательных платежей. Проверьте даты и суммы в плане.',
  'PLAN_HORIZON_LIMIT':
      'В финансовый план войдут только первые 12 месяцев расчёта.',
  'ALREADY_PLANNED':
      'План уже предусматривает эту доплату. Повторно переносить её не нужно.',
  'NO_ELIGIBLE_DEBT': 'Нет подходящего долга для доплаты. Проверьте остатки и условия договора.',
  'REDUCE_EXTRA': 'Уменьшите доплату и повторите расчёт.',
  'REVIEW_PLAN': 'Проверьте параметры финансового плана.',
  'INSUFFICIENT_FUNDS': 'Свободных денег на всю доплату не хватает.',
  'REDIRECT_AVAILABLE': 'Можно направить освободившийся платёж на другой долг.',
  'VERIFY_FINAL_INTEREST_AND_FEES': 'Уточните итоговые проценты и комиссии.',
  'REPEATED_MONTHLY_MINIMUM': 'Минимальный платёж повторяется каждый месяц.',
  'MONTHLY_CASH_FLOW': 'Расчёт по месяцам.',
  'NO_NEW_BORROWING': 'Без новых заимствований.',
  'PRIORITIZE_GRACE_DEADLINE': 'Приоритет срока льготного платежа.',
  'PRIORITIZE_CASH_FLOW': 'Приоритет снижения нагрузки.',
  'PROPORTIONAL_LOWER_PAYMENT':
      'Предполагается пропорциональное снижение взноса.',
  'START_INCLUSIVE_END_EXCLUSIVE':
      'День начала периода включён, день окончания исключён.',
  'ESTIMATED': 'Расчётная оценка.',
  'EUROPEAN_30E/360':
      'Для расчёта в каждом месяце принимают 30 дней, в году — 360.',
  'ASSUMED_ACT/365': 'Метод банка не указан. Для оценки берём фактические дни и 365 дней в году.',
  'REVIEW_REQUIRED': 'Проверьте разбивку перед записью.',
  'CHARGES_FIRST': 'Начисления покрываются в первую очередь.',
};
List<Widget> warnings(Iterable<String> codes) => [
  for (final code in codes.toSet())
    Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(
        noticeText[code] ?? 'Уточните условия расчёта у кредитора.',
        style: const TextStyle(color: amberInk, fontSize: 13),
      ),
    ),
];

const dayCountNames = {
  '': 'Неизвестно · оценка по 365 дням',
  'ACT/365': 'Фактические дни, год 365 дней',
  'ACT/366': 'Фактические дни, год 366 дней',
  '30/360': 'Месяц 30 дней, год 360 дней',
};

class InterestHelp extends StatelessWidget {
  const InterestHelp({super.key});
  @override
  Widget build(BuildContext context) => const ExpansionTile(
    tilePadding: EdgeInsets.zero,
    title: Text('Как начисляются проценты', style: TextStyle(fontSize: 14)),
    children: [
      Text(
        'Проценты за период зависят от остатка долга, годовой ставки и доли года. При ACT/365 фактическое число дней делят на 365, при ACT/366 — на 366. При 30/360 месяц принимают за 30 дней. Сверьте метод и округление с договором.',
        style: hint,
      ),
    ],
  );
}

List<Widget> calculationNotes(Iterable<String> codes, {bool showHelp = true}) {
  const limits = {
    'UNKNOWN_RATE_EXCLUDED',
    'GRACE_NOT_GUARANTEED',
    'EXTRA_RESTRICTED',
    'VERIFY_FINAL_INTEREST_AND_FEES',
    'UNKNOWN_ALLOCATION',
    'UNKNOWN_MINIMUM',
    'MINIMUM_BELOW_CHARGES',
  };
  final unique = codes.toSet();
  return [
    ...warnings(unique.where(limits.contains)),
    for (final code in unique.difference(limits))
      if (noticeText[code] case final String text)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(text, style: hint),
        ),
    if (showHelp) const InterestHelp(),
  ];
}

DateTime debtDay(Debt d) => BusinessCalendar(d.zone).today;
DateTime earlier(DateTime a, DateTime b) => a.isBefore(b) ? a : b;
DateTime later(DateTime a, DateTime b) => a.isAfter(b) ? a : b;
DateTime followingMonth(DateTime a) => DateTime(
  a.year,
  a.month + 1,
  a.day.clamp(1, DateTime(a.year, a.month + 2, 0).day),
);

String? fractionRate(String text) {
  final v = text.trim().replaceAll(',', '.');
  if (!RegExp(r'^\d{1,12}([.]\d{1,8})?$').hasMatch(v)) return null;
  final parts = v.split('.');
  final digits = parts.first.padLeft(3, '0');
  final f =
      (digits.substring(digits.length - 2) +
              (parts.length == 2 ? parts.last : ''))
          .replaceFirst(RegExp(r'0+$'), '');
  return BigInt.parse(digits.substring(0, digits.length - 2)).toString() +
      (f.isEmpty ? '' : '.$f');
}

String ratePct(String? rate) {
  if (rate == null) return '';
  final parts = rate.split('.');
  final fraction = (parts.length == 1 ? '' : parts.last).padRight(2, '0');
  final rest = fraction.substring(2).replaceFirst(RegExp(r'0+$'), '');
  return BigInt.parse(parts.first + fraction.substring(0, 2)).toString() +
      (rest.isEmpty ? '' : ',$rest');
}

String splitText(Json split) => components.entries
    .map((e) => '${e.value}  ${rub(split[e.key] as String)}')
    .join('\n');

List<Widget> statementMetrics(Json item) => [
  if (item['minimum_payment'] case final String min)
    Metric('Минимум до ${displayDate(item['due_date'] as String)}', rub(min)),
  if (item['grace_amount'] case final String grace)
    Metric(
      'Для льготы до ${displayDate(item['grace_until'] as String)}',
      rub(grace),
    ),
];

class SplitDraft {
  SplitDraft([Json? initial])
    : fields = {
        for (final key in components.keys)
          key: TextEditingController(
            text: amountText(initial?[key] as String?),
          ),
      };
  final Map<String, TextEditingController> fields;
  void dispose() {
    for (final c in fields.values) {
      c.dispose();
    }
  }

  List<Widget> inputs({ValueChanged<String>? changed}) => [
    for (final entry in fields.entries) ...[
      gap,
      Label(components[entry.key]!),
      AmountField(entry.value, zero: true, onChanged: changed),
    ],
  ];
  Json get values => {
    for (final entry in fields.entries) entry.key: decimal(entry.value.text)!,
  };
  bool exact(String amount) =>
      values.values.cast<String>().fold(
        BigInt.zero,
        (sum, v) => sum + kopecks(v),
      ) ==
      kopecks(amount);
}

typedef DebtChoice = ChoiceField;
typedef DebtText = ShortTextField;
typedef DebtBody<T> = LoadedBody<T>;

Future<T?> openDebtPage<T>(BuildContext context, Widget screen) =>
    Navigator.push<T>(context, MaterialPageRoute(builder: (_) => screen));
