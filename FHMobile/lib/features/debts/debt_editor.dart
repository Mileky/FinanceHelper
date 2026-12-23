import 'package:material_ui/material_ui.dart';
import 'package:timezone/timezone.dart' as tz;

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/debt_models.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/date_field.dart';
import '../../core/ui/field_feedback.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import '../calendar/calendar_ui.dart';
import 'debt_ui.dart';

class DebtEditor extends StatefulWidget {
  const DebtEditor(this.api, this.calendar, {this.debt, super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  final Debt? debt;
  @override
  State<DebtEditor> createState() => _DebtEditorState();
}

class _DebtEditorState extends State<DebtEditor>
    with FieldFeedback<DebtEditor> {
  Debt? get debt => widget.debt;
  Json get old => debt?.terms ?? const {};
  final form = GlobalKey<FormState>();
  final name = TextEditingController(),
      creditor = TextEditingController(),
      opening = TextEditingController(),
      limit = TextEditingController();
  late String kind = debt?.kind ?? 'CONSUMER',
      zone = debt?.zone ?? widget.calendar.name;
  late String method =
      old['method'] as String? ?? (debt == null ? 'ANNUITY' : 'MANUAL');
  late String basis = old['day_count'] as String? ?? '';
  late String rounding = old['rounding'] as String? ?? 'HALF_UP';
  late String timing = old['timing'] as String? ?? 'PERIOD';
  late final rate = TextEditingController(
    text: ratePct(old['annual_rate'] as String?),
  );
  late final periods = TextEditingController(
    text: (old['periods'] ?? 12).toString(),
  );
  late final minimum = TextEditingController(
    text: amountText(old['minimum_payment'] as String?),
  );
  late final changes = TextEditingController(
    text: [
      for (final v in (old['rate_changes'] as List? ?? const []).cast<Json>())
        '${v['effective_from']} ${ratePct(v['annual_rate'] as String)}',
    ].join('\n'),
  );
  late final dates = TextEditingController(
    text: (old['due_dates'] as List? ?? const []).join('\n'),
  );
  late bool custom = dates.text.isNotEmpty,
      hasMinimum = minimum.text.isNotEmpty;
  late bool shorten = old['allow_shorten'] == true,
      lower = old['allow_lower'] == true;
  bool confirmed = false, hasLimit = false;
  bool get card => kind == 'CARD';
  bool get calculated => method != 'MANUAL';
  DateTime get today => BusinessCalendar(zone).today;
  late DateTime from = debt == null
      ? today
      : later(today, debt!.schedule.effective);
  late DateTime first = followingMonth(from);
  String? error;

  @override
  void dispose() {
    for (final v in [
      name,
      creditor,
      opening,
      limit,
      rate,
      periods,
      minimum,
      changes,
      dates,
    ]) {
      v.dispose();
    }
    super.dispose();
  }

  void fail(String message) => setState(() => error = message);
  bool validDate(String date) =>
      RegExp(r'^\d{4}-\d\d-\d\d$').hasMatch(date) &&
      DateTime.tryParse(date) != null &&
      isoDay(DateTime.parse(date)) == date;
  List<String> lines(TextEditingController c) => c.text
      .split('\n')
      .map((v) => v.trim())
      .where((v) => v.isNotEmpty)
      .toList();

  Future<void> save() async {
    FocusScope.of(context).unfocus();
    if (!form.currentState!.validate()) return;
    final fraction = fractionRate(rate.text);
    final customDates = lines(dates);
    if (custom && calculated) {
      var prev = isoDay(from);
      if (customDates.isEmpty || customDates.length > 600) {
        return fail('Укажите от 1 до 600 дат.');
      }
      for (final date in customDates) {
        if (!validDate(date) || date.compareTo(prev) <= 0) {
          return fail(
            'Даты взносов должны идти по возрастанию после ${localDay(from)} в формате ГГГГ-ММ-ДД.',
          );
        }
        prev = date;
      }
    }
    final rates = <Json>[];
    for (final line in lines(changes)) {
      final parts = line.split(RegExp(r'\s+'));
      if (parts.length != 2 ||
          !validDate(parts.first) ||
          fractionRate(parts.last) == null ||
          rates.isNotEmpty &&
              parts.first.compareTo(rates.last['effective_from'] as String) <=
                  0) {
        return fail(
          'Проверьте даты и ставки. Формат строки — ГГГГ-ММ-ДД 12,5. Даты должны идти по возрастанию.',
        );
      }
      rates.add({
        'effective_from': parts.first,
        'annual_rate': fractionRate(parts.last),
      });
    }
    final terms = <String, dynamic>{
      'method': method,
      'annual_rate': ?fraction,
      if (basis != '') 'day_count': basis,
      'timing': timing,
      'rounding': rounding,
      if (rates.isNotEmpty) 'rate_changes': rates,
      if (hasMinimum) 'minimum_payment': decimal(minimum.text),
      if (calculated) ...{
        if (custom)
          'due_dates': customDates
        else ...{
          'periods': int.parse(periods.text.trim()),
          'first_due_date': isoDay(first),
        },
        'allow_shorten': shorten,
        'allow_lower': lower,
      },
    };
    final d = debt;
    final input = <String, dynamic>{
      'terms': terms,
      if (d == null) ...{
        'kind': kind,
        'name': name.text.trim(),
        'creditor': creditor.text.trim(),
        'opening_date': isoDay(from),
        'opening_balance': decimal(opening.text),
        'opening_source': confirmed ? 'VERIFIED_CREDITOR' : 'USER',
        'timezone': zone,
        if (card && hasLimit) 'credit_limit': decimal(limit.text),
      } else
        'effective_from': isoDay(from),
    };
    final result = await review(
      context,
      d == null ? 'Добавить долг?' : 'Обновить условия?',
      [
        d?.name ?? name.text.trim(),
        d?.creditor ?? creditor.text.trim(),
        if (d == null)
          'Долг  ${rub(input['opening_balance'] as String)} · ${confirmed ? 'Подтверждён' : 'Введён вручную'}',
        'С ${localDay(from)} · $zone',
        '${methods[method]} · ${fraction == null ? 'Ставка неизвестна' : '${ratePct(fraction)}% годовых'}',
        if (calculated)
          custom
              ? 'Дат в графике — ${customDates.length}'
              : 'С ${localDay(first)} · ${periods.text} мес.',
        if (hasMinimum) 'Минимальный взнос  ${rub(decimal(minimum.text)!)}',
        if (rates.isNotEmpty) 'Изменения ставки\n${changes.text.trim()}',
        if (calculated && shorten) 'Можно сократить срок',
        if (calculated && lower) 'Можно уменьшить взнос',
        if (d != null) '\nФактические платежи сохранятся. Подтверждённый график кредитора имеет приоритет.',
        '\nДвижений по денежным счетам не будет.',
      ].join('\n'),
      d == null ? 'Добавить' : 'Сохранить',
      (key, _) async {
        if (d == null) {
          await widget.api.createDebt(input, key);
        } else {
          await widget.api.recordDebt(d, DebtAction.terms, input, key);
        }
      },
      onInvalid: showIssues,
    );
    if (mounted) finishReview(context, result);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(debt == null ? 'Новый долг' : 'Изменить условия'),
    ),
    body: Body(
      children: [
        Form(
          key: form,
          onChanged: clearIssues,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (debt == null) ...[
                DebtChoice(
                  'Вид обязательства',
                  kinds,
                  kind,
                  (v) => changeField(() {
                    kind = v;
                    method =
                        const {
                          'CARD',
                          'PERSONAL',
                          'OTHER',
                          'INSTALLMENT',
                        }.contains(v)
                        ? 'MANUAL'
                        : 'ANNUITY';
                  }),
                  icon: Icons.account_balance_outlined,
                ),
                ?fieldHint('kind'),
                gap,
                DebtText(
                  'Название',
                  name,
                  example: 'Например, ремонт квартиры',
                ),
                ?fieldHint('name'),
                gap,
                DebtText('Кредитор', creditor),
                ?fieldHint('creditor'),
                gap,
                const Label('Известный остаток долга'),
                AmountField(opening, zero: card),
                ?fieldHint('opening_balance'),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Остаток подтверждён кредитором'),
                  value: confirmed,
                  onChanged: (v) => changeField(() => confirmed = v),
                ),
                if (card) ...[
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Указать лимит карты'),
                    value: hasLimit,
                    onChanged: (v) => changeField(() => hasLimit = v),
                  ),
                  if (hasLimit) ...[
                    const Label('Кредитный лимит'),
                    AmountField(limit),
                    ?fieldHint('credit_limit'),
                    gap,
                  ],
                ],
                const Label('Часовой пояс договора'),
                PickField(
                  text: zone,
                  icon: Icons.public,
                  tap: () async {
                    final v = await chooseValue(context, 'Часовой пояс', {
                      for (final z in tz.timeZoneDatabase.locations.keys)
                        if (z == 'UTC' || z.contains('/')) z: z,
                    }, selected: zone);
                    if (mounted && v != null) {
                      changeField(() {
                        zone = v;
                        from = earlier(from, today);
                      });
                    }
                  },
                ),
                ?fieldHint('timezone'),
                gap,
              ] else ...[
                Text(debt!.name, style: section),
                gap,
              ],
              Label(debt == null ? 'Дата остатка' : 'Применить с даты'),
              DateField(
                from,
                (v) => changeField(() {
                  from = v;
                  first = followingMonth(v);
                }),
                today: today,
                first: debt?.schedule.effective,
                last: debt == null ? today : DateTime(9998, 12, 31),
              ),
              ?fieldHint(debt == null ? 'opening_date' : 'effective_from'),
              gap,
              const Divider(),
              gap,
              ?fieldHint('terms'),
              if (!card) ...[
                DebtChoice(
                  'График платежей',
                  methods,
                  method,
                  (v) => changeField(() => method = v),
                  icon: Icons.calendar_month_outlined,
                ),
                ?fieldHint('terms.method'),
                gap,
              ],
              if (!calculated)
                const Text(
                  'График можно ввести по данным кредитора в карточке долга.',
                  style: hint,
                ),
              if (!calculated) gap,
              const Label('Годовая ставка, %'),
              TextFormField(
                controller: rate,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  hintText: 'Например, 12,5',
                  suffixText: '%',
                ),
                validator: (v) {
                  if (v!.trim().isEmpty) {
                    return calculated
                        ? 'Для расчёта укажите ставку. Для беспроцентного долга введите 0.'
                        : null;
                  }
                  return fractionRate(v) == null
                      ? 'Проверьте ставку, до 8 знаков после запятой'
                      : null;
                },
              ),
              ?fieldHint('terms.annual_rate'),
              if (calculated) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Свой список дат'),
                  value: custom,
                  onChanged: (v) => changeField(() => custom = v),
                ),
                if (custom) ...[
                  const Label('Даты взносов по одной в строке'),
                  TextFormField(
                    controller: dates,
                    minLines: 3,
                    maxLines: 8,
                    decoration: const InputDecoration(hintText: 'ГГГГ-ММ-ДД'),
                  ),
                  ?fieldHint('terms.due_dates', nested: true),
                ] else ...[
                  const Label('Первый платёж'),
                  DateField(
                    first,
                    (v) => changeField(() => first = v),
                    today: today,
                    first: nextDay(from),
                    last: DateTime(9999, 12, 31),
                  ),
                  ?fieldHint('terms.first_due_date'),
                  gap,
                  const Label('Количество месяцев'),
                  TextFormField(
                    controller: periods,
                    keyboardType: TextInputType.number,
                    validator: (v) {
                      final n = int.tryParse(v!.trim(), radix: 10);
                      return n == null || n < 1 || n > 600
                          ? 'Укажите от 1 до 600 месяцев'
                          : null;
                    },
                  ),
                  ?fieldHint('terms.periods'),
                ],
                gap,
                const Text('Досрочное погашение', style: section),
                const Text(
                  'Выберите разрешённые договором варианты.',
                  style: hint,
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Сократить срок'),
                  value: shorten,
                  onChanged: (v) => changeField(() => shorten = v!),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Уменьшить платёж'),
                  value: lower,
                  onChanged: (v) => changeField(() => lower = v!),
                ),
              ],
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Известен минимальный платёж'),
                value: hasMinimum,
                onChanged: (v) => changeField(() => hasMinimum = v),
              ),
              if (hasMinimum) ...[
                const Label('Минимальный платёж'),
                AmountField(minimum, zero: true),
                ?fieldHint('terms.minimum_payment'),
              ],
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('Начисление процентов'),
                maintainState: true,
                children: [
                  DebtChoice(
                    'База дней',
                    dayCountNames,
                    basis,
                    (v) => changeField(() => basis = v),
                  ),
                  const InterestHelp(),
                  gap,
                  DebtChoice(
                    'Период округления',
                    const {'PERIOD': 'За период', 'DAILY': 'Ежедневно'},
                    timing,
                    (v) => changeField(() => timing = v),
                  ),
                  gap,
                  DebtChoice(
                    'Округление половины',
                    const {'HALF_UP': 'Вверх', 'HALF_EVEN': 'К чётному'},
                    rounding,
                    (v) => changeField(() => rounding = v),
                  ),
                  gap,
                  const Label('Изменения ставки, дата и процент'),
                  TextFormField(
                    controller: changes,
                    minLines: 2,
                    maxLines: 6,
                    decoration: const InputDecoration(
                      hintText: '2027-01-01 12,5\n2027-03-01 11',
                    ),
                  ),
                  gap,
                ],
              ),
              ?fieldHint('terms.day_count'),
              ?fieldHint('terms.timing'),
              ?fieldHint('terms.rounding'),
              ?fieldHint('terms.rate_changes', nested: true),
              gap,
              if (error != null) Notice(error!),
              Primary('Проверить условия', save),
            ],
          ),
        ),
      ],
    ),
  );
}
