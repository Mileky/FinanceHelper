import 'package:material_ui/material_ui.dart';

import '../../core/network/debt_models.dart';
import '../../core/ui/field_feedback.dart';
import '../debts/debt_ui.dart' show SplitDraft, splitText;
import 'import_ui.dart';
import 'matches.dart';

class DecisionScreen extends StatefulWidget {
  const DecisionScreen(
    this.api,
    this.calendar,
    this.batch,
    this.row,
    this.catalog, {
    required this.link,
    this.transfer,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final ImportBatch batch;
  final ImportRow row;
  final CalendarCatalog catalog;
  final bool link;
  final TransferOption? transfer;
  @override
  State<DecisionScreen> createState() => _DecisionScreenState();
}

class _DecisionScreenState extends State<DecisionScreen>
    with FieldFeedback<DecisionScreen> {
  ImportRow get r => widget.row;
  CalendarCatalog get catalog => widget.catalog;
  bool get link => widget.link;
  late final today = widget.calendar.today;
  late final accounts = catalog.active(today);
  late Account? account = accounts
      .where((a) => a.id == r.accountId)
      .firstOrNull;
  late Account? target = accounts
      .where(
        (a) =>
            a.id == (widget.transfer?.to.id ?? r.decision['target_account_id']),
      )
      .firstOrNull;
  late DateTime? day = r.day;
  late final kinds = r.direction == 'INCOME'
      ? const {'INCOME': 'Доход', 'REFUND': 'Возврат покупки'}
      : const {
          'EXPENSE': 'Расход',
          'TRANSFER': 'Перевод',
          'DEBT_PAYMENT': 'Платёж по долгу',
        };
  late String kind = widget.transfer != null
      ? 'TRANSFER'
      : kinds.containsKey(r.kind)
      ? r.kind
      : r.direction;
  late Category? category = catalog
      .choices(r.direction)
      .where(r.acceptsCategory)
      .firstOrNull;
  final form = GlobalKey<FormState>();
  late final pair = TextEditingController(
    text: (widget.transfer?.toNumber ?? r.pair)?.toString(),
  );
  late final split = SplitDraft(
    r.decision['split'] as Json? ??
        const {
          'principal': '0.00',
          'interest': '0.00',
          'fees': '0.00',
          'penalties': '0.00',
        },
  );
  final parts = <Allocation, TextEditingController>{};
  ImportMatch? match;
  Occurrence? event;
  Operation? purchase;
  Debt? debt;
  Installment? installment;
  bool busy = false;
  String? error;
  bool get regular => link ? match?.kind == r.direction : kind == r.direction;
  bool get validDay => day != null && !day!.isAfter(today);
  @override
  void dispose() {
    pair.dispose();
    split.dispose();
    for (final c in parts.values) {
      c.dispose();
    }
    super.dispose();
  }

  void invalid(String message) => setState(() => error = message);
  void resetLinks() {
    if (kind == 'TRANSFER') pair.clear();
    match = null;
    event = null;
    purchase = null;
    debt = null;
    installment = null;
    error = null;
  }

  Future<void> guard(Future<void> Function() task) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await task();
    } on ApiError catch (e) {
      if (mounted) invalid(e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  bool ready() {
    if (!validDay) {
      invalid('Укажите дату не позднее сегодняшней.');
      return false;
    }
    if (account == null) {
      invalid('Выберите счёт.');
      return false;
    }
    return true;
  }

  Future<void> pickSource({bool destination = false}) async {
    final a = await pickAccount(
      context,
      accounts.where((a) => !destination || a.id != account?.id),
      heading: destination ? 'Счёт зачисления' : 'Счёт операции',
      selected: destination ? target?.id : account?.id,
    );
    if (!mounted || a == null) return;
    changeField(() {
      if (destination) {
        if (target?.id != a.id) pair.clear();
        target = a;
      } else {
        account = a;
        if (target?.id == a.id) target = null;
        resetLinks();
      }
    });
  }

  Future<void> findMatch() async {
    if (!ready()) return;
    final m = await pushImport<ImportMatch>(
      context,
      MatchPicker(widget.api, r, account!, day!),
    );
    if (mounted && m != null) {
      changeField(() {
        match = m;
        event = null;
        error = null;
      });
    }
  }

  Future<void> findPurchase() async {
    if (!ready()) return;
    final op = await pushImport<Operation>(
      context,
      PurchasePicker(widget.api, r, day!),
    );
    if (!mounted || op == null) return;
    for (final c in parts.values) {
      c.dispose();
    }
    parts.clear();
    if (op.allocations.length > 1) {
      for (final a in op.allocations) {
        parts[a] = TextEditingController(text: '0');
      }
    }
    changeField(() {
      purchase = op;
      error = null;
    });
  }

  Future<void> pickEvent() async {
    if (!ready()) return;
    await guard(() async {
      final d = day!;
      final events = await widget.api.occurrences(
        isoDay(DateTime(d.year, d.month, d.day - 31)),
        isoDay(DateTime(d.year, d.month, d.day + 31)),
        filters: CalendarFilters(kind: 'RECURRING', direction: r.direction),
      );
      final choices = events
          .where(
            (e) =>
                e.canPay &&
                (e.accountId == null || e.accountId == account!.id) &&
                (e.estimated || kopecks(e.remaining) >= kopecks(r.amount)),
          )
          .toList();
      choices.sort(
        (a, b) => a.due
            .difference(d)
            .inDays
            .abs()
            .compareTo(b.due.difference(d).inDays.abs()),
      );
      if (!mounted) return;
      final id = await chooseValue(
        context,
        'События за 31 день до и после операции',
        {
          for (final e in choices)
            e.id: '${e.name} · ${localDay(e.due)} · ${rub(e.remaining)}',
        },
        selected: event?.id,
      );
      if (!mounted || id == null) return;
      changeField(() {
        event = choices.firstWhere((e) => e.id == id);
        category ??= catalog
            .choices(r.direction)
            .where((c) => c.id == event!.categoryId)
            .firstOrNull;
      });
    });
  }

  Future<void> pickDebt() async {
    if (!ready()) return;
    await guard(() async {
      final choices = (await widget.api.debts()).where(
        (d) => !d.closed && !d.opening.isAfter(day!),
      );
      if (!mounted) return;
      final id = await chooseValue(context, 'Долг для погашения', {
        for (final d in choices)
          d.id: '${d.name} · ${d.creditor} · ${rub(d.principal)}',
      }, selected: debt?.id);
      if (mounted && id != null) {
        changeField(() {
          debt = choices.firstWhere((d) => d.id == id);
          installment = null;
        });
      }
    });
  }

  Future<void> suggestSplit() async {
    if (!ready() || debt == null) return;
    await guard(() async {
      final proposal = await widget.api.proposePayment(debt!, {
        'business_date': isoDay(day!),
        'amount': r.amount,
        'account_id': account!.id,
        'installment_id': ?installment?.id,
      });
      if (!mounted) return;
      if (proposal.split == null) {
        invalid('Состав платежа неизвестен. Укажите его вручную.');
        return;
      }
      for (final e in split.fields.entries) {
        e.value.text = amountText(proposal.split![e.key]);
      }
    });
  }

  Future<void> selectCategory() async {
    final c = await pickCategory(
      context,
      catalog.choices(r.direction),
      selected: category?.id,
    );
    if (mounted && c != null) {
      changeField(() {
        category = c;
        error = null;
      });
    }
  }

  Future<void> save() async {
    if (!ready()) return;
    if (!form.currentState!.validate()) {
      invalid('Проверьте суммы частей.');
      return;
    }
    final actionKind = link ? match?.kind : kind;
    if (actionKind == null) {
      return invalid('Выберите уже проведённую операцию.');
    }
    final item = <String, dynamic>{
      'number': r.number,
      'action': link ? 'LINK_EXISTING' : 'CREATE',
      'kind': actionKind,
      'date': isoDay(day!),
      'account_id': account!.id,
    };
    final details = <String>[
      '№${r.number} · ${kindLabel(actionKind)} · ${rowAmount(r)}',
      '${account!.name} · ${localDay(day!)}',
    ];
    if (link) {
      item['fact_id'] = match!.id;
      details.add(match!.label);
    } else {
      switch (kind) {
        case 'INCOME':
        case 'EXPENSE':
          if (category == null) return invalid('Выберите категорию.');
          item['category'] = category!.reference;
          details.add(category!.name);
        case 'TRANSFER':
          if (target == null || target == account) {
            return invalid('Выберите другой счёт зачисления.');
          }
          item['target_account_id'] = target!.id;
          details.add('На счёт «${target!.name}»');
          if (pair.text.trim().isNotEmpty) {
            final number = int.tryParse(pair.text.trim());
            if (number == null || number <= 0 || number == r.number) {
              return invalid('Укажите номер приходной строки.');
            }
            item['pair_number'] = number;
            details.add('Одна операция для строк №${r.number} и №$number');
          }
        case 'REFUND':
          if (purchase == null) return invalid('Выберите исходную покупку.');
          item['purchase_id'] = purchase!.id;
          details.add(
            'Покупка · ${localDay(purchase!.date)} · ${rub(purchase!.amount)}',
          );
          if (parts.isNotEmpty) {
            final values = <Json>[];
            var total = BigInt.zero;
            for (final e in parts.entries) {
              final amount = decimal(e.value.text)!;
              if (amount == '0.00') continue;
              if (e.key.id == null || kopecks(amount) > available(e.key)) {
                return invalid(
                  'Превышен остаток по части «${e.key.category.name}».',
                );
              }
              total += kopecks(amount);
              values.add({'allocation_id': e.key.id, 'amount': amount});
              details.add('${e.key.category.name} · ${rub(amount)}');
            }
            if (total != kopecks(r.amount)) {
              return invalid('Сумма частей должна совпасть с возвратом.');
            }
            item['refund_parts'] = values;
          }
        case 'DEBT_PAYMENT':
          if (debt == null) return invalid('Выберите долг.');
          if (!split.exact(r.amount)) {
            return invalid('Сумма частей должна совпасть с платежом.');
          }
          item.addAll({
            'debt_id': debt!.id,
            'debt_revision': debt!.revision,
            'installment_id': ?installment?.id,
            'split': split.values,
          });
          details.addAll([
            debt!.name,
            if (installment != null) 'Взнос · ${localDay(installment!.due)}',
            splitText(split.values),
          ]);
      }
    }
    if (regular && event != null) {
      item.addAll({
        'occurrence_id': event!.id,
        'occurrence_revision': event!.revision,
      });
      details.add('Календарь · ${event!.name} · ${localDay(event!.due)}');
    }
    if (r.pair != null && item['pair_number'] != r.pair) {
      details.add('Связь с парной строкой №${r.pair} будет снята.');
    }
    if (r.decision['occurrence_id'] != null && event == null) {
      details.add('Прежняя привязка к календарю будет снята.');
    }
    if (!link && r.warnings.contains('POSSIBLE_DUPLICATE')) {
      details.add(
        'Есть похожая запись. После подтверждения импорта будет создана отдельная операция.',
      );
    }
    details.add(
      link
          ? 'Повторного движения денег не будет.'
          : 'Операция появится только после подтверждения импорта.',
    );
    final result = await review(
      context,
      link ? 'Связать с существующей записью?' : 'Подготовить новую операцию?',
      details.join('\n'),
      'Сохранить решение',
      (key, _) async {
        await widget.api.decideImport(widget.batch, [item], key);
      },
      onInvalid: showIssues,
    );
    if (mounted) finishReview(context, result);
  }

  BigInt available(Allocation a) =>
      kopecks(a.amount) - kopecks(a.refunded ?? '0.00');
  List<Widget> get transferFields => [
    const Label('На счёт'),
    PickField(
      text: target?.name ?? 'Выбрать счёт зачисления',
      icon: Icons.south_west,
      tap: () => pickSource(destination: true),
    ),
    ?fieldHint('items[0].target_account_id'),
    gap,
    const Label('Номер приходной строки, если есть'),
    TextField(
      controller: pair,
      onChanged: (_) => clearIssues(),
      keyboardType: TextInputType.number,
    ),
    ?fieldHint('items[0].pair_number'),
    smallGap,
    const Text(
      'Для двух сторон одного перевода укажите номер из выписки. Дата, сумма и счёт зачисления должны совпадать.',
      style: hint,
    ),
    if (r.transfer?.canPair == true &&
        account?.id == r.accountId &&
        day == r.day)
      for (final option in r.transfer!.options)
        if (option.fromNumber == r.number && option.toNumber != null)
          TextButton(
            onPressed: () => changeField(() {
              pair.text = '${option.toNumber}';
              target = accounts.where((a) => a.id == option.to.id).firstOrNull;
            }),
            child: Text(
              'Строка №${option.toNumber} · ${accountName(catalog, option.to.id)}',
            ),
          ),
  ];
  List<Widget> get refundFields => [
    const Label('Исходная покупка'),
    PickField(
      text: purchase == null
          ? 'Выбрать покупку'
          : '${localDay(purchase!.date)} · ${rub(purchase!.amount)}\n${operationSummary(purchase!)}',
      icon: Icons.receipt_long_outlined,
      tap: findPurchase,
    ),
    ?fieldHint('items[0].purchase_id'),
    ?fieldHint('items[0].refund_parts', nested: true),
    for (final e in parts.entries) ...[
      gap,
      Label(
        '${e.key.category.name} · до ${rub(fromKopecks(available(e.key)))}',
      ),
      AmountField(e.value, zero: true),
    ],
  ];
  List<Widget> get debtFields => [
    const Label('Долг'),
    PickField(
      text: debt?.name ?? 'Выбрать долг',
      icon: Icons.account_balance_outlined,
      tap: pickDebt,
    ),
    ?fieldHint('items[0].debt_id'),
    ?fieldHint('items[0].debt_revision'),
    if (debt != null) ...[
      gap,
      ChoiceField(
        'Взнос по графику',
        {
          '': 'Без привязки',
          for (final i in debt!.schedule.items)
            if (i.unpaid) i.id: '${localDay(i.due)} · ${rub(i.remaining)}',
        },
        installment?.id ?? '',
        (id) => changeField(() => installment = debt!.findRow(id)),
      ),
      TextButton(
        onPressed: suggestSplit,
        child: const Text('Предложить разбивку'),
      ),
      const Text('Сверьте состав платежа с выпиской кредитора.', style: hint),
      ...split.inputs(),
      ?fieldHint('items[0].split', nested: true),
      ?fieldHint('items[0].installment_id'),
    ],
  ];
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(link ? 'Связать операцию' : 'Настроить операцию'),
    ),
    body: AbsorbPointer(
      absorbing: busy,
      child: Body(
        children: [
          Form(
            key: form,
            onChanged: clearIssues,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Panel(
                  children: [
                    Text('Строка №${r.number}', style: hint),
                    smallGap,
                    Text(rowAmount(r), style: title),
                    if (r.description.isNotEmpty) Text(r.description),
                    gap,
                    ?fieldHint('items[0].number'),
                    const Label('Счёт операции'),
                    PickField(
                      text: account?.name ?? 'Выбрать счёт',
                      icon: Icons.account_balance_wallet_outlined,
                      tap: pickSource,
                    ),
                    ?fieldHint('items[0].account_id'),
                    gap,
                    const Label('Дата операции'),
                    ImportDateField(
                      day,
                      (v) => changeField(() {
                        day = v;
                        resetLinks();
                      }),
                      today: today,
                    ),
                    ?fieldHint('items[0].date'),
                    if (account != null &&
                        validDay &&
                        day!.isBefore(account!.openingDate))
                      const Text(
                        'Потребуется согласие на перенос начала учёта.',
                        style: hint,
                      ),
                  ],
                ),
                gap,
                Panel(
                  children: [
                    if (link) ...[
                      const Label('Уже внесённая операция или платёж'),
                      PickField(
                        text: match?.label ?? 'Найти в учёте',
                        icon: Icons.search,
                        tap: findMatch,
                      ),
                      ?fieldHint('items[0].fact_id'),
                      smallGap,
                      const Text(
                        'Связь сохранит уже внесённую сумму без повторного списания или зачисления.',
                        style: hint,
                      ),
                    ] else ...[
                      ChoiceField(
                        'Тип операции',
                        kinds,
                        kind,
                        (v) => changeField(() {
                          kind = v;
                          event = null;
                          error = null;
                        }),
                      ),
                      gap,
                      ?fieldHint('items[0].kind'),
                      if (regular) ...[
                        const Label('Категория'),
                        PickField(
                          text: category?.name ?? 'Выбрать категорию',
                          icon: Icons.category_outlined,
                          tap: selectCategory,
                        ),
                        ?fieldHint('items[0].category', nested: true),
                        ModelCategoryNotice(r, category),
                      ],
                      if (kind == 'TRANSFER') ...transferFields,
                      if (kind == 'REFUND') ...refundFields,
                      if (kind == 'DEBT_PAYMENT') ...debtFields,
                    ],
                    if (regular) ...[
                      gap,
                      const Label('Календарь · по желанию'),
                      PickField(
                        text: event == null
                            ? 'Выбрать событие'
                            : '${event!.name} · ${localDay(event!.due)}',
                        icon: Icons.event,
                        tap: pickEvent,
                      ),
                      ?fieldHint('items[0].occurrence_id'),
                      ?fieldHint('items[0].occurrence_revision'),
                      if (event != null)
                        TextButton(
                          onPressed: () => changeField(() => event = null),
                          child: const Text('Убрать событие'),
                        ),
                    ],
                  ],
                ),
                if (error != null) ...[gap, Notice(error!)],
                gap,
                Primary('Проверить решение', save, busy: busy),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
