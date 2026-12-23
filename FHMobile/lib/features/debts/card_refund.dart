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
import '../operations/refund_screen.dart' show availablePart, refundable;
import 'debt_ui.dart';

class CardReturnParts {
  CardReturnParts(this.purchase)
    : fields = {
        if (purchase.allocations.length > 1)
          for (final p in purchase.allocations)
            if (availablePart(p) > BigInt.zero) p: TextEditingController(),
      };
  final Operation purchase;
  final Map<Allocation, TextEditingController> fields;
  String get limit => fromKopecks(refundable(purchase));

  void dispose() {
    for (final c in fields.values) {
      c.dispose();
    }
  }

  void fill() {
    for (final e in fields.entries) {
      e.value.text = amountText(fromKopecks(availablePart(e.key)));
    }
  }

  String? validate(String amount) {
    if (kopecks(amount) > refundable(purchase)) {
      return 'Сумма превышает остаток покупки.';
    }
    if (purchase.allocations.length == 1) return null;
    var total = BigInt.zero;
    for (final e in fields.entries) {
      final value = decimal(e.value.text.trim().isEmpty ? '0' : e.value.text);
      if (value == null ||
          value.startsWith('-') ||
          kopecks(value) > availablePart(e.key)) {
        return 'Проверьте сумму по части «${e.key.category.name}».';
      }
      if (e.key.id == null) return 'Обновите данные покупки.';
      total += kopecks(value);
    }
    return total == kopecks(amount)
        ? null
        : 'Сумма частей должна совпасть с возвратом.';
  }

  List<Json> get selected => [
    for (final e in fields.entries)
      if (e.value.text.trim().isNotEmpty && decimal(e.value.text) != '0.00')
        {'allocation_id': e.key.id, 'amount': decimal(e.value.text)},
  ];

  List<String> get summary => [
    for (final e in fields.entries)
      if (e.value.text.trim().isNotEmpty && decimal(e.value.text) != '0.00')
        '${e.key.category.name} · ${rub(decimal(e.value.text)!)}',
  ];

  List<Widget> get inputs => [
    if (fields.isNotEmpty) ...[
      gap,
      const Text('По частям покупки', style: section),
      smallGap,
      const Text('Заполните только возвращаемые части.', style: hint),
      for (final e in fields.entries) ...[
        gap,
        Label(
          '${e.key.category.name} · до ${rub(fromKopecks(availablePart(e.key)))}',
        ),
        TextFormField(
          controller: e.value,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(hintText: '0,00', suffixText: '₽'),
        ),
      ],
    ],
  ];
}

class CardRefundScreen extends StatefulWidget {
  const CardRefundScreen(
    this.api,
    this.calendar,
    this.debt,
    this.purchase,
    this.accounts, {
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final Debt debt;
  final DebtFact purchase;
  final List<Account> accounts;
  @override
  State<CardRefundScreen> createState() => _CardRefundState();
}

class _CardRefundState extends State<CardRefundScreen> {
  late Future<Operation> data = load();
  Future<Operation> load() => widget.api.operation(widget.purchase.id);

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Возврат по карте')),
    body: DebtBody(data, () => setState(() => data = load()), (p) {
      if (p.debtId != widget.debt.id ||
          p.kind != 'EXPENSE' ||
          p.id != widget.purchase.id ||
          refundable(p) <= BigInt.zero) {
        return const Body(
          children: [
            Notice('Нет доступной суммы возврата. Обновите историю карты.'),
          ],
        );
      }
      return _ReturnForm(widget, p);
    }),
  );
}

class _ReturnForm extends StatefulWidget {
  const _ReturnForm(this.input, this.purchase);
  final CardRefundScreen input;
  final Operation purchase;
  @override
  State<_ReturnForm> createState() => _ReturnFormState();
}

class _ReturnFormState extends State<_ReturnForm> {
  final form = GlobalKey<FormState>();
  final amount = TextEditingController(), reference = TextEditingController();
  late final parts = CardReturnParts(widget.purchase);
  Debt get d => widget.input.debt;
  late final cashToday = earlier(widget.input.calendar.today, debtDay(d));
  late final accounts = widget.input.accounts
      .where(
        (a) =>
            !a.archived &&
            !a.openingDate.isAfter(cashToday) &&
            !widget.purchase.date.isAfter(cashToday),
      )
      .toList();
  Account? account;
  DateTime get today => account == null ? debtDay(d) : cashToday;
  DateTime get first =>
      later(widget.purchase.date, account?.openingDate ?? d.opening);
  late DateTime day = today;
  String? error;

  @override
  void dispose() {
    parts.dispose();
    amount.dispose();
    reference.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (!form.currentState!.validate()) return;
    final value = decimal(amount.text)!;
    final issue = parts.validate(value);
    if (issue != null) {
      setState(() => error = issue);
      return;
    }
    final a = account;
    if (a == null && kopecks(value) > kopecks(d.principal)) {
      setState(
        () => error = 'Возврат на карту превышает текущий долг. Укажите меньшую сумму или выберите денежный счёт.',
      );
      return;
    }
    final draft = <String, dynamic>{
      'amount': value,
      'business_date': isoDay(day),
      'purchase_id': widget.purchase.id,
      'account_id': ?a?.id,
      if (parts.fields.isNotEmpty) 'allocations': parts.selected,
      if (reference.text.trim().isNotEmpty) 'reference': reference.text.trim(),
    };
    final result = await review(
      context,
      'Записать возврат?',
      [
        '${d.name} · ${localDay(day)} · ${rub(value)}',
        ...parts.summary,
        if (a == null)
          'Долг  ${rub(d.principal)} → ${rub(previewBalance(d.principal, value, true))}'
        else ...[
          '${a.name}  ${rub(a.balance)} → ${rub(previewBalance(a.balance, value, false))}',
          'Долг по карте останется ${rub(d.principal)}.',
        ],
        if (draft['reference'] != null) draft['reference'],
        'Чистые расходы уменьшатся в месяце возврата. Доход не изменится.',
      ].join('\n'),
      'Записать',
      (key, token) => widget.input.api.recordDebt(
        d,
        DebtAction.refund,
        draft,
        key,
        confirmation: token,
      ),
    );
    if (mounted) finishReview(context, result);
  }

  @override
  Widget build(BuildContext context) => Body(
    children: [
      Form(
        key: form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Panel(
              children: [
                Text(widget.input.purchase.merchant ?? d.name, style: section),
                Metric(
                  'Покупка · ${localDay(widget.purchase.date)}',
                  rub(widget.purchase.amount),
                ),
                Metric('Доступно к возврату', rub(parts.limit), color: pine),
                Metric('Долг по карте', rub(d.principal)),
              ],
            ),
            gap,
            DebtChoice(
              'Куда поступили деньги',
              {
                'card': 'На кредитную карту',
                for (final a in accounts) a.id: 'На счёт · ${a.name}',
              },
              account?.id ?? 'card',
              (id) => setState(() {
                account = accounts.where((a) => a.id == id).firstOrNull;
                day = earlier(later(day, first), today);
                error = null;
              }),
            ),
            smallGap,
            Text(
              account == null
                  ? 'Задолженность по карте уменьшится.'
                  : 'Счёт пополнится. Долг по карте не изменится.',
              style: hint,
            ),
            gap,
            const Label('Дата возврата'),
            DateField(
              day,
              (v) => setState(() => day = v),
              today: today,
              first: first,
            ),
            gap,
            const Label('Сумма возврата'),
            AmountField(amount),
            TextButton(
              onPressed: () {
                amount.text = amountText(parts.limit);
                parts.fill();
              },
              child: const Text('Весь остаток'),
            ),
            ...parts.inputs,
            gap,
            DebtText(
              'Комментарий · необязательно',
              reference,
              required: false,
              max: 200,
            ),
            gap,
            if (error != null) ...[Notice(error!), gap],
            Primary('Проверить возврат', save),
          ],
        ),
      ),
    ],
  );
}
