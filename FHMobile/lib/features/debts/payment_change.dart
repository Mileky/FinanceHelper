import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/debt_models.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/date_field.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import 'debt_ui.dart';

class PaymentChange extends StatefulWidget {
  const PaymentChange(
    this.api,
    this.calendar,
    this.debt,
    this.payment,
    this.accounts, {
    required this.reverse,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final Debt debt;
  final DebtFact payment;
  final Map<String, Account> accounts;
  final bool reverse;

  @override
  State<PaymentChange> createState() => _PaymentChangeState();
}

class _PaymentChangeState extends State<PaymentChange> {
  Debt get d => widget.debt;
  DebtFact get old => widget.payment;
  Account get original => widget.accounts[old.accountId]!;
  bool get cancel => widget.reverse;
  final form = GlobalKey<FormState>();
  final reason = TextEditingController();
  late final amount = TextEditingController(text: amountText(old.amount));
  late final split = SplitDraft(old.split);
  late final extra = TextEditingController(
    text: amountText(old.early ?? '0.00'),
  );
  late final document = TextEditingController(text: old.reference);
  late final today = earlier(debtDay(d), widget.calendar.today);
  late Account account = original;
  late DateTime day = old.date;
  late String rowId = old.installmentId ?? '';
  late String option = old.option ?? 'WAIT';
  late bool verified = old.source == 'VERIFIED_CREDITOR';
  String? error;
  late Future<Schedule> basis = load();
  Future<Schedule> load() => !cancel && (old.early ?? '0.00') != '0.00'
      ? widget.api.scheduleBefore(d, old.revision)
      : Future.value(d.schedule);

  @override
  void dispose() {
    for (final c in [amount, extra, document, reason]) {
      c.dispose();
    }
    split.dispose();
    super.dispose();
  }

  BigInt remaining(Installment row) {
    if (row.id != old.installmentId) return kopecks(row.remaining);
    final paid =
        kopecks(row.paid) - kopecks(old.amount) + kopecks(old.early ?? '0.00');
    return kopecks(row.amount) - (paid.isNegative ? BigInt.zero : paid);
  }

  BigInt? get difference {
    final total = decimal(amount.text);
    if (total == null) return null;
    var left = kopecks(total);
    for (final field in split.fields.values) {
      final value = decimal(field.text);
      if (value == null || value.startsWith('-')) return null;
      left -= kopecks(value);
    }
    return left;
  }

  void updateTotals(String _) => setState(() => error = null);

  void invalid(String message) => setState(() => error = message);

  Future<void> save(List<Installment> rows) async {
    if (!form.currentState!.validate()) return;
    final why = reason.text.trim();
    final restored = kopecks(d.principal) + kopecks(old.split!['principal']);
    final total = cancel ? '0.00' : decimal(amount.text)!;
    final early = cancel || d.card ? '0.00' : decimal(extra.text)!;
    final principal = cancel ? BigInt.zero : kopecks(split.values['principal']);
    final regular = kopecks(total) - kopecks(early);
    final row = rows.where((r) => r.id == rowId).firstOrNull;
    Json? replacement;
    if (!cancel) {
      if (!split.exact(total)) {
        return invalid('Сумма частей должна совпасть с платежом до копейки.');
      }
      if (principal > restored || principal < kopecks(early)) {
        return invalid(
          'Основная часть должна покрывать досрочную сумму и не превышать долг до платежа.',
        );
      }
      if (regular > BigInt.zero && rows.isNotEmpty && row == null) {
        return invalid('Выберите взнос для обычной части платежа.');
      }
      if (!d.card &&
          regular > BigInt.zero &&
          row != null &&
          regular > remaining(row)) {
        return invalid(
          'Обычная часть превышает остаток взноса. Уточните досрочную часть.',
        );
      }
      if (day.isBefore(later(d.opening, account.openingDate)) ||
          day.isAfter(today)) {
        return invalid('Проверьте дату платежа и начало учёта по счёту.');
      }
      replacement = {
        'amount': total,
        'business_date': isoDay(day),
        'account_id': account.id,
        'split': split.values,
        'source': verified ? 'VERIFIED_CREDITOR' : 'USER',
        if (verified) 'reference': document.text.trim(),
        if (regular > BigInt.zero && row != null) 'installment_id': row.id,
        if (early != '0.00') ...{
          'early_amount': early,
          if (option != 'WAIT') 'early_option': option,
        },
      };
    }
    String describe(Map<String, Account> current) {
      final original = current[old.accountId]!;
      final account = current[this.account.id]!;
      final moneyBack = kopecks(original.balance) + kopecks(old.amount);
      final same = account.id == original.id;
      final after = fromKopecks(
        (same ? moneyBack : kopecks(account.balance)) - kopecks(total),
      );
      return [
        d.name,
        'Было · ${localDay(old.date)} · ${rub(old.amount)}\n${original.name}\n${splitText(old.split!)}',
        if (!cancel) ...[
          '\nСтанет · ${localDay(day)} · ${rub(total)}\n${account.name}\n${splitText(split.values)}',
          if (regular > BigInt.zero && row != null)
            'Взнос за ${localDay(row.due)}',
          if (early != '0.00')
            'Досрочно  ${rub(early)} · ${options[option] ?? 'Уточнить график позже'}',
          if (verified) document.text.trim(),
        ],
        '\nОстатки после записи',
        if (!same)
          '${original.name}  ${rub(original.balance)} → ${rub(fromKopecks(moneyBack))}',
        '${account.name}  ${rub(account.balance)} → ${rub(after)}',
        if (after.startsWith('-')) 'На счёте будет отрицательный остаток.',
        'Основной долг  ${rub(d.principal)} → ${rub(fromKopecks(restored - principal))}',
        '\nПричина · $why',
        'Изменится только учёт. Приложение не отправляет деньги в банк.',
      ].join('\n');
    }

    final result = await review(
      context,
      cancel ? 'Отменить платёж?' : 'Заменить платёж?',
      describe({account.id: account, original.id: original}),
      cancel ? 'Подтвердить отмену' : 'Заменить платёж',
      (key, token) => widget.api.changePayment(
        d,
        old,
        why,
        key,
        replacement: replacement,
        confirmation: token,
      ),
      cash: CashContext(widget.api, describe),
      destructive: cancel,
      accounts: {account.id: account.name, original.id: original.name},
    );
    if (mounted) finishReview(context, result);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(cancel ? 'Отмена платежа' : 'Исправление платежа'),
    ),
    body: DebtBody(basis, () => setState(() => basis = load()), (schedule) {
      final rows = schedule.items
          .where((row) => remaining(row) > BigInt.zero)
          .toList();
      final choices = {
        for (final row in rows)
          row.id: '${localDay(row.due)} · ${rub(fromKopecks(remaining(row)))}',
      };
      return Body(
        children: [
          Form(
            key: form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Panel(
                  children: [
                    Text(d.name, style: section),
                    smallGap,
                    Text(
                      '${original.name} · ${localDay(old.date)}',
                      style: hint,
                    ),
                    Metric('Исходный платёж', rub(old.amount)),
                    Metric(
                      'Из него основной долг',
                      rub(old.split!['principal']),
                    ),
                  ],
                ),
                gap,
                if (cancel) ...[
                  const Text(
                    'Сумма вернётся на исходный счёт в учёте. Долг и календарь будут пересчитаны, история сохранится.',
                  ),
                  if ((old.early ?? '0.00') != '0.00')
                    const Text('Восстановится предыдущий график.'),
                  gap,
                ],
                if (old.operationId != null) ...[
                  const Notice(
                    'Исходный расход, заменённый этим платежом, автоматически не восстановится.',
                  ),
                  gap,
                ],
                DebtText(
                  'Причина',
                  reason,
                  max: 500,
                  example: cancel ? 'Платёж не прошёл' : 'Уточнение по выписке',
                ),
                if (!cancel) ...[
                  gap,
                  const Label('Счёт списания'),
                  PickField(
                    text: account.name,
                    icon: Icons.account_balance_wallet_outlined,
                    tap: () async {
                      final a = await pickAccount(
                        context,
                        widget.accounts.values
                            .where(
                              (a) =>
                                  !a.archived && !a.openingDate.isAfter(today),
                            )
                            .toList(),
                        selected: account.id,
                        heading: 'Счёт списания',
                      );
                      if (mounted && a != null) {
                        setState(() {
                          account = a;
                          day = later(day, a.openingDate);
                        });
                      }
                    },
                  ),
                  gap,
                  const Label('Дата оплаты'),
                  DateField(
                    day,
                    (v) => setState(() => day = v),
                    today: today,
                    first: later(d.opening, account.openingDate),
                  ),
                  gap,
                  const Label('Новая сумма платежа'),
                  AmountField(amount, onChanged: updateTotals),
                  if (choices.isNotEmpty) ...[
                    gap,
                    DebtChoice(
                      'Взнос по графику',
                      {'': 'Без привязки', ...choices},
                      choices.containsKey(rowId) ? rowId : '',
                      (v) => setState(() => rowId = v),
                    ),
                  ],
                  gap,
                  const Text('Состав платежа', style: section),
                  ...split.inputs(changed: updateTotals),
                  if (difference case final BigInt left) ...[
                    smallGap,
                    Metric(
                      left.isNegative
                          ? 'Сверх суммы платежа'
                          : 'Осталось распределить',
                      rub(fromKopecks(left.abs())),
                      color: left == BigInt.zero ? pine : danger,
                    ),
                  ],
                  if (!d.card) ...[
                    gap,
                    const Label('Досрочная часть основного долга'),
                    AmountField(
                      extra,
                      zero: true,
                      onChanged: (_) => setState(() {}),
                    ),
                    if ((decimal(extra.text) ?? '0.00') != '0.00') ...[
                      gap,
                      DebtChoice(
                        'После погашения',
                        {
                          'WAIT': 'Уточнить график позже',
                          for (final item in options.entries)
                            if (schedule
                                    .terms['allow_${item.key.toLowerCase()}'] ==
                                true)
                              item.key: item.value,
                        },
                        option,
                        (v) => setState(() => option = v),
                      ),
                      const Text(
                        'При полностью досрочном платеже взнос по графику не используется.',
                        style: hint,
                      ),
                    ],
                  ],
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Подтверждено кредитором'),
                    value: verified,
                    onChanged: (v) => setState(() => verified = v),
                  ),
                  if (verified)
                    DebtText('Документ или источник', document, max: 200),
                ],
                gap,
                if (error != null) ...[Notice(error!), gap],
                Primary(
                  cancel ? 'Проверить отмену' : 'Проверить исправление',
                  () => save(rows),
                ),
              ],
            ),
          ),
        ],
      );
    }),
  );
}
