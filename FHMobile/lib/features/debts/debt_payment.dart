import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/calendar_models.dart';
import '../../core/network/debt_models.dart';
import '../../core/network/errors.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/date_field.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import '../calendar/payment_screen.dart';
import '../history/operation_tile.dart';
import 'debt_ui.dart';

typedef _Basis = ({Debt debt, CalendarCatalog catalog});

class DebtPaymentScreen extends StatefulWidget {
  const DebtPaymentScreen(
    this.api,
    this.calendar,
    this.debtId, {
    this.installmentId,
    this.earlyOnly = false,
    this.remaining,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final String debtId;
  final String? installmentId, remaining;
  final bool earlyOnly;
  @override
  State<DebtPaymentScreen> createState() => _DebtPaymentScreenState();
}

class _DebtPaymentScreenState extends State<DebtPaymentScreen> {
  late Future<_Basis> data = load();
  Future<_Basis> load() async => (
    debt: await widget.api.debt(widget.debtId),
    catalog: CalendarCatalog(await widget.api.accountChoices(), []),
  );
  void reload() => setState(() {
    data = load();
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.earlyOnly ? 'Досрочный платёж' : 'Платёж по долгу'),
    ),
    body: DebtBody(data, reload, (basis) {
      final d = basis.debt;
      final row = widget.installmentId == null
          ? null
          : d.findRow(widget.installmentId!);
      if (d.closed ||
          widget.installmentId != null &&
              (row?.unpaid != true ||
                  widget.remaining != null &&
                      row!.remaining != widget.remaining)) {
        return Body(
          children: [
            const Notice(
              'Сумма или график изменились. Обновите данные и выберите взнос заново.',
            ),
            Primary(
              'Обновить',
              () => Navigator.pop(context, ReviewResult.conflict),
            ),
          ],
        );
      }
      final today = earlier(widget.calendar.today, debtDay(d));
      final accounts = basis.catalog.active(today);
      if (accounts.isEmpty || today.isBefore(d.opening)) {
        return Body(
          children: [
            Notice(
              accounts.isEmpty
                  ? 'Для оплаты нужен активный денежный счёт.'
                  : 'Дата начала учёта ещё не наступила в часовом поясе счёта.',
              retry: reload,
            ),
          ],
        );
      }
      return _PaymentForm(widget.api, basis, row, today, widget.earlyOnly);
    }),
  );
}

class _PaymentForm extends StatefulWidget {
  const _PaymentForm(
    this.api,
    this.basis,
    this.row,
    this.today,
    this.earlyOnly,
  );
  final FinanceApi api;
  final _Basis basis;
  final Installment? row;
  final DateTime today;
  final bool earlyOnly;
  @override
  State<_PaymentForm> createState() => _PaymentFormState();
}

class _PaymentFormState extends State<_PaymentForm> {
  Debt get d => widget.basis.debt;
  Installment? get row => widget.row;
  List<Account> get accounts => widget.basis.catalog.active(widget.today);
  late Account account = accounts.first;
  late DateTime date = widget.today;
  final form = GlobalKey<FormState>();
  late final amount = TextEditingController(text: amountText(row?.remaining));
  final extra = TextEditingController();
  String option = 'WAIT';
  bool mixed = false, busy = false;
  Operation? existing;
  String? error;
  bool get early => mixed || widget.earlyOnly;

  @override
  void dispose() {
    amount.dispose();
    extra.dispose();
    super.dispose();
  }

  Future<void> match() async {
    final op = await openDebtPage<Operation>(
      context,
      OperationPicker.debt(
        widget.api,
        widget.basis.catalog,
        d.name,
        (op) =>
            !op.hasRefunds &&
            !op.date.isBefore(d.opening) &&
            !op.date.isAfter(widget.today) &&
            accounts.any((a) => a.id == op.accountId),
      ),
    );
    if (!mounted || op == null) return;
    setState(() {
      existing = op;
      account = accounts.firstWhere((a) => a.id == op.accountId);
      date = op.date;
      amount.text = amountText(op.amount);
      error = null;
    });
  }

  Future<void> propose() async {
    if (busy || !form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    final total = decimal(amount.text)!;
    final advance = widget.earlyOnly
        ? total
        : mixed
        ? decimal(extra.text)!
        : '0.00';
    final regular = kopecks(total) - kopecks(advance);
    if (mixed && regular <= BigInt.zero) {
      setState(
        () => error = 'Досрочная часть должна быть меньше общей суммы. Для отдельного взноса откройте досрочное погашение из карточки долга.',
      );
      return;
    }
    if (row != null && !d.card && regular > kopecks(row!.remaining)) {
      setState(
        () => error = 'Обычная часть превышает остаток по взносу. Уточните досрочную часть.',
      );
      return;
    }
    if (kopecks(advance) > kopecks(d.principal)) {
      setState(() => error = 'Досрочная сумма превышает основной долг.');
      return;
    }
    final draft = <String, dynamic>{
      'business_date': isoDay(date),
      'amount': total,
      'account_id': account.id,
      'installment_id': ?row?.id,
      if (early) 'early_amount': advance,
      if (early && option != 'WAIT') 'early_option': option,
      if (existing != null) ...{
        'operation_id': existing!.id,
        'operation_revision': existing!.revision,
      },
    };
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result = await widget.api.proposePayment(d, draft);
      if (!mounted) return;
      final outcome = await openDebtPage<ReviewResult>(
        context,
        _AllocationScreen(widget.api, d, account, draft, result),
      );
      if (mounted && outcome != null) finishReview(context, outcome);
    } on ApiError catch (e) {
      if (!mounted) return;
      if (e.code == 'FINANCE_CONFLICT') {
        Navigator.pop(context, ReviewResult.conflict);
        return;
      }
      setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Body(
    children: [
      AbsorbPointer(
        absorbing: busy,
        child: Form(
          key: form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Panel(
                children: [
                  Text(d.name, style: section),
                  smallGap,
                  Metric('Основной долг', rub(d.principal)),
                  if (row != null) ...[
                    Metric('Срок взноса', localDay(row!.due)),
                    Metric(
                      d.card ? 'Остаток минимума' : 'Осталось по взносу',
                      rub(row!.remaining),
                      color: pine,
                    ),
                  ],
                ],
              ),
              gap,
              if (existing == null) ...[
                Label(
                  mixed ? 'Общая сумма с досрочной частью' : 'Сумма платежа',
                ),
                AmountField(amount),
                if (widget.earlyOnly)
                  TextButton(
                    onPressed: () => amount.text = amountText(d.principal),
                    child: const Text('Весь основной долг'),
                  ),
                gap,
                const Label('Счёт списания'),
                PickField(
                  text: account.name,
                  icon: Icons.account_balance_wallet_outlined,
                  tap: () async {
                    final a = await pickAccount(
                      context,
                      accounts,
                      heading: 'Счёт списания',
                      selected: account.id,
                    );
                    if (mounted && a != null) {
                      setState(() {
                        account = a;
                        date = later(date, a.openingDate);
                      });
                    }
                  },
                ),
                smallGap,
                Text('Баланс  ${rub(account.balance)}', style: hint),
                gap,
                const Label('Дата оплаты'),
                DateField(
                  date,
                  (v) => setState(() => date = v),
                  today: widget.today,
                  first: later(account.openingDate, d.opening),
                ),
                TextButton.icon(
                  onPressed: match,
                  icon: const Icon(Icons.link_rounded),
                  label: const Text('Выбрать расход из истории'),
                ),
              ] else ...[
                OperationTile(
                  existing!,
                  accounts: widget.basis.catalog.accounts,
                  onTap: null,
                ),
                const Text(
                  'Выбранный расход будет заменён платежом по долгу. Второго списания не будет.',
                  style: hint,
                ),
                TextButton(
                  onPressed: () => setState(() => existing = null),
                  child: const Text('Ввести новый платёж'),
                ),
              ],
              if (!d.card && !widget.earlyOnly && d.principal != '0.00')
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Часть суммы досрочно'),
                  value: mixed,
                  onChanged: (v) => setState(() => mixed = v),
                ),
              if (mixed) ...[
                const Label('Досрочная часть'),
                AmountField(extra),
                gap,
              ],
              if (early) ...[
                const Text(
                  'Досрочная часть целиком уменьшает основной долг. Проценты и комиссии уточните у кредитора.',
                  style: hint,
                ),
                gap,
                if (d.calculated &&
                    (d.terms['allow_shorten'] == true ||
                        d.terms['allow_lower'] == true))
                  DebtChoice(
                    'После погашения',
                    {
                      'WAIT': 'Уточнить график позже',
                      for (final e in options.entries)
                        if (d.terms['allow_${e.key.toLowerCase()}'] == true)
                          e.key: e.value,
                    },
                    option,
                    (v) => setState(() => option = v),
                  ),
                if (option == 'WAIT')
                  const Text(
                    'При частичном погашении график сохранится до сверки.',
                    style: hint,
                  ),
              ],
              gap,
              if (error != null) Notice(error!),
              Primary('Проверить распределение', propose, busy: busy),
            ],
          ),
        ),
      ),
    ],
  );
}

class _AllocationScreen extends StatefulWidget {
  const _AllocationScreen(
    this.api,
    this.debt,
    this.account,
    this.draft,
    this.proposal,
  );
  final FinanceApi api;
  final Debt debt;
  final Account account;
  final Json draft;
  final DebtProposal proposal;
  @override
  State<_AllocationScreen> createState() => _AllocationScreenState();
}

class _AllocationScreenState extends State<_AllocationScreen> {
  final form = GlobalKey<FormState>();
  late Account account = widget.account;
  late final split = SplitDraft(widget.proposal.split);
  final reference = TextEditingController();
  bool verified = false;
  late bool manual = widget.proposal.split == null;
  String get source => verified
      ? 'VERIFIED_CREDITOR'
      : manual
      ? 'USER'
      : 'ESTIMATED';
  String? error;
  String get amount => widget.draft['amount'] as String;
  @override
  void dispose() {
    split.dispose();
    reference.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (!form.currentState!.validate()) return;
    final d = widget.debt;
    final draft = widget.draft;
    final a = account;
    final parts = split.values;
    final principal = parts['principal'] as String;
    final early = draft['early_amount'] as String? ?? '0.00';
    if (!split.exact(amount)) {
      setState(
        () =>
            error = 'Сумма всех частей должна совпасть с платежом до копейки.',
      );
      return;
    }
    if (kopecks(principal) < kopecks(early) ||
        kopecks(principal) > kopecks(d.principal)) {
      setState(
        () => error = 'Основная часть должна покрывать досрочную сумму и не превышать долг.',
      );
      return;
    }
    final input = <String, dynamic>{
      ...draft,
      'account_id': a.id,
      'split': parts,
      'source': source,
      if (source == 'VERIFIED_CREDITOR') 'reference': reference.text.trim(),
    };
    final matched = draft['operation_id'] != null;
    final option = draft['early_option'] as String?;
    String describe(Map<String, Account> current) {
      final a = current[account.id]!;
      final balance = previewBalance(a.balance, amount, true);
      return [
        d.name,
        '${displayDate(draft['business_date'] as String)} · ${rub(amount)}',
        a.name,
        if (matched)
          'Исходный расход заменится платежом. Баланс не изменится.'
        else ...[
          'Баланс  ${rub(a.balance)} → ${rub(balance)}',
          if (balance.startsWith('-')) 'Отрицательный остаток',
        ],
        '\n${sourcesOfDebt[source]}',
        splitText(parts),
        if (early != '0.00') 'В том числе досрочно  ${rub(early)}',
        if (option != null) options[option]!,
        '\nОстаток долга  ${rub(previewBalance(d.principal, principal, true))}',
        'Это запись в учёте. Приложение не переводит деньги кредитору.',
      ].join('\n');
    }

    final result = await review(
      context,
      'Записать платёж?',
      describe({a.id: a}),
      'Записать платёж',
      (key, token) async {
        await widget.api.recordDebt(
          d,
          DebtAction.pay,
          input,
          key,
          confirmation: token,
        );
      },
      accounts: {a.id: a.name},
      cash: CashContext(
        widget.api,
        describe,
        onAlternative: matched ? null : (a) => setState(() => account = a),
      ),
    );
    if (mounted) finishReview(context, result);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Распределение')),
    body: Body(
      children: [
        Form(
          key: form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Panel(
                children: [
                  Text(widget.debt.name, style: section),
                  Metric('Всего', rub(amount), color: pine),
                  if (widget.draft['operation_id'] == null)
                    Metric('Счёт списания', account.name),
                  if (widget.draft['early_amount'] case final String v)
                    Metric('В том числе досрочно', rub(v)),
                  Text(
                    widget.proposal.split == null
                        ? 'Разбивка неизвестна. Укажите все четыре части, включая нулевые.'
                        : 'Расчётная разбивка. Проверьте суммы по данным кредитора.',
                    style: hint,
                  ),
                  if (widget.proposal.assumptions.contains('CHARGES_FIRST'))
                    ...warnings(['CHARGES_FIRST']),
                ],
              ),
              ...split.inputs(
                changed: (_) {
                  if (!manual) setState(() => manual = true);
                },
              ),
              gap,
              if (source == 'USER')
                const Text('Источник · По данным пользователя', style: hint),
              if (source == 'ESTIMATED')
                const Text('Источник · Расчётная оценка', style: hint),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Разбивка подтверждена кредитором'),
                value: source == 'VERIFIED_CREDITOR',
                onChanged: (v) => setState(() => verified = v),
              ),
              if (source == 'VERIFIED_CREDITOR')
                DebtText('Документ или источник', reference, max: 200),
              gap,
              if (error != null) Notice(error!),
              Primary('Проверить платёж', save),
            ],
          ),
        ),
      ],
    ),
  );
}
