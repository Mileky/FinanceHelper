import 'package:material_ui/material_ui.dart';

import '../../core/network/debt_models.dart';
import '../../core/ui/field_feedback.dart';
import '../debts/card_refund.dart';
import '../debts/debt_ui.dart' show SplitDraft, splitText, debtDay, earlier;
import 'import_ui.dart';

class CardDecision extends StatefulWidget {
  const CardDecision(
    this.api,
    this.calendar,
    this.batch,
    this.row,
    this.catalog,
    this.card, {
    required this.link,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final ImportBatch batch;
  final ImportRow row;
  final CalendarCatalog catalog;
  final Debt card;
  final bool link;
  @override
  State<CardDecision> createState() => _CardDecisionState();
}

class _CardDecisionState extends State<CardDecision>
    with FieldFeedback<CardDecision> {
  ImportRow get r => widget.row;
  Debt get card => widget.card;
  bool get link => widget.link;
  bool get incoming => r.direction == 'INCOME';
  final form = GlobalKey<FormState>();
  late final today = earlier(debtDay(card), widget.calendar.today);
  late DateTime? selectedDay = r.day;
  DateTime? get validDay {
    final d = selectedDay;
    return d == null || d.isBefore(card.opening) || d.isAfter(today) ? null : d;
  }

  late String kind = incoming
      ? (r.edited &&
                r.cardId == card.id &&
                const {'CARD_REFUND', 'DEBT_PAYMENT'}.contains(r.kind)
            ? r.kind
            : '')
      : 'CARD_PURCHASE';
  late final accounts = widget.catalog.active(today);
  late Account? cash = accounts.where((a) => a.id == r.accountId).firstOrNull;
  late final categories = widget.catalog.choices('EXPENSE');
  late Category? category = categories.where(r.acceptsCategory).firstOrNull;
  late final number = TextEditingController(text: r.purchaseNumber?.toString());
  late final pair = TextEditingController(text: r.pair?.toString());
  late final split = SplitDraft(
    r.decision['split'] as Json? ??
        {
          'principal': r.amount,
          'interest': '0.00',
          'fees': '0.00',
          'penalties': '0.00',
        },
  );
  late String installment =
      r.decision['installment_id'] as String? ?? card.next?.id ?? '';
  DebtFact? fact;
  CardReturnParts? parts;
  String? error;
  bool busy = false;

  @override
  void dispose() {
    number.dispose();
    pair.dispose();
    split.dispose();
    parts?.dispose();
    super.dispose();
  }

  void clearMatch() {
    fact = null;
    parts?.dispose();
    parts = null;
    error = null;
  }

  String describe(DebtFact f) => [
    switch (f.kind) {
      'PURCHASE' => 'Покупка',
      'REFUND' => 'Возврат',
      _ => 'Платёж',
    },
    localDay(f.date),
    rub(f.amount),
    ?f.merchant,
    ?f.description,
    if (f.accountId != null) accountName(widget.catalog, f.accountId),
    '№${f.revision}',
  ].join(' · ');

  Future<void> choose() async {
    if (busy) return;
    final day = validDay;
    if (day == null) return invalid('Уточните дату операции по карте.');
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final facts = await widget.api.debtFacts(card.id);
      final choices = <String, DebtFact>{};
      final returned = <String, BigInt>{};
      for (final f in facts) {
        if (f.purchaseId case final String id) {
          returned[id] = (returned[id] ?? BigInt.zero) + kopecks(f.amount);
        }
      }
      for (final f in facts) {
        if (link) {
          if (isoDay(f.date) != isoDay(day) ||
              f.amount != r.amount ||
              !(incoming
                  ? (f.activePayment ||
                        f.kind == 'REFUND' && f.accountId == null)
                  : f.kind == 'PURCHASE')) {
            continue;
          }
        } else {
          if (f.kind != 'PURCHASE' || f.date.isAfter(day)) continue;
          if (kopecks(f.amount) - (returned[f.id] ?? BigInt.zero) <
              kopecks(r.amount)) {
            continue;
          }
        }
        choices[f.id] = f;
      }
      if (!mounted) return;
      if (choices.isEmpty) {
        return invalid(
          'Подходящих записей по этой карте нет. Проверьте сумму и дату.',
        );
      }
      setState(() => busy = false);
      final ids = r.candidates.map((c) => c['id']).toSet();
      final id = await chooseValue(
        context,
        link ? 'Найти в учёте' : 'Исходная покупка',
        {
          for (final f in choices.values)
            f.id: '${ids.contains(f.id) ? 'Совпадение · ' : ''}${describe(f)}',
        },
        selected: fact?.id,
      );
      if (!mounted || id == null) return;
      if (!link) setState(() => busy = true);
      final purchase = link ? null : await widget.api.operation(id);
      if (!mounted) return;
      if (purchase != null &&
          (purchase.debtId != card.id ||
              purchase.id != id ||
              purchase.kind != 'EXPENSE')) {
        return invalid('Обновите данные покупки.');
      }
      changeField(() {
        clearMatch();
        fact = choices[id];
        number.clear();
        if (purchase != null) parts = CardReturnParts(purchase);
      });
    } on ApiError catch (e) {
      if (mounted) invalid(e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void invalid(String message) => setState(() => error = message);

  Future<void> save() async {
    if (busy || !form.currentState!.validate()) return;
    final day = validDay;
    if (day == null) return invalid('Уточните дату операции по карте.');
    final type = link
        ? switch (fact?.kind) {
            'PURCHASE' => 'CARD_PURCHASE',
            'PAYMENT' => 'DEBT_PAYMENT',
            'REFUND' => 'CARD_REFUND',
            _ => '',
          }
        : kind;
    if (type.isEmpty) {
      return invalid(
        link ? 'Выберите учтённую запись.' : 'Укажите вид поступления.',
      );
    }
    final item = <String, dynamic>{
      'number': r.number,
      'kind': type,
      'action': link ? 'LINK_EXISTING' : 'CREATE',
      'card_id': card.id,
      'date': isoDay(day),
      'debt_revision': card.revision,
    };
    final lines = [
      '№${r.number} · ${kindLabel(type)} · ${rub(r.amount)}',
      '${card.name} · ${localDay(day)}',
    ];
    if (link) {
      item['fact_id'] = fact!.id;
      lines.add(describe(fact!));
    } else if (type == 'CARD_PURCHASE') {
      if (category == null) return invalid('Выберите категорию.');
      item['category'] = category!.reference;
      lines.add('${category!.name} · увеличатся долг и расходы.');
    } else if (type == 'CARD_REFUND') {
      if (parts != null) {
        final issue = parts!.validate(r.amount);
        if (issue != null) return invalid(issue);
        item['purchase_id'] = fact!.id;
        if (parts!.fields.isNotEmpty) item['refund_parts'] = parts!.selected;
        lines.addAll([describe(fact!), ...parts!.summary]);
      } else {
        final n = int.tryParse(number.text.trim());
        if (n == null || n < 1 || n >= r.number) {
          return invalid('Укажите номер более ранней строки покупки.');
        }
        item['purchase_number'] = n;
        lines.add('Покупка из строки №$n');
      }
      lines.add('Уменьшатся долг по карте и чистые расходы.');
    } else if (type == 'DEBT_PAYMENT') {
      if (cash == null || day.isBefore(cash!.openingDate)) {
        return invalid('Выберите действующий на эту дату счёт списания.');
      }
      if (!split.exact(r.amount)) {
        return invalid('Сумма частей должна совпасть с платежом.');
      }
      item.addAll({
        'account_id': cash!.id,
        'split': split.values,
        if (installment.isNotEmpty) 'installment_id': installment,
      });
      lines.addAll([
        'Списание со счёта «${cash!.name}»',
        splitText(split.values),
      ]);
      if (pair.text.trim().isNotEmpty) {
        final n = int.tryParse(pair.text.trim());
        if (n == null || n <= 0 || n == r.number) {
          return invalid('Укажите номер расходной строки счёта.');
        }
        item['pair_number'] = n;
        lines.add('Строки №$n и №${r.number} будут проведены одним платежом.');
      }
    } else {
      return invalid('Выберите вид операции по карте.');
    }
    if (r.pair != null && item['pair_number'] != r.pair) {
      lines.add('Связь со строкой №${r.pair} будет снята.');
    }
    if (!link && r.warnings.contains('POSSIBLE_DUPLICATE')) {
      lines.add('Есть похожая запись. Будет создана новая операция.');
    }
    lines.add(
      link
          ? 'Повторного движения денег не будет.'
          : 'Операция появится только после подтверждения импорта.',
    );
    final result = await review(
      context,
      link ? 'Связать с существующей записью?' : 'Подготовить новую операцию?',
      lines.join('\n'),
      'Сохранить решение',
      (key, _) => widget.api.decideImport(widget.batch, [item], key),
      onInvalid: showIssues,
    );
    if (mounted) finishReview(context, result);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('Строка №${r.number}')),
    body: Body(
      children: [
        AbsorbPointer(
          absorbing: busy,
          child: Form(
            key: form,
            onChanged: clearIssues,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Panel(
                  children: [
                    Text(card.name, style: section),
                    smallGap,
                    Text(rowAmount(r), style: title),
                    if (r.description.isNotEmpty) Text(r.description),
                    Metric('Долг по карте', rub(card.principal)),
                    ?fieldHint('items[0].card_id'),
                    ?fieldHint('items[0].number'),
                  ],
                ),
                gap,
                const Label('Дата операции'),
                ImportDateField(
                  selectedDay,
                  (v) => changeField(() {
                    selectedDay = v;
                    clearMatch();
                  }),
                  today: today,
                  first: card.opening,
                ),
                ?fieldHint('items[0].date'),
                gap,
                if (link) ...[
                  const Text(
                    'Выберите проведённую операцию той же карты с совпадающими суммой, датой и направлением.',
                    style: hint,
                  ),
                  gap,
                  PickField(
                    text: fact == null ? 'Найти в учёте' : describe(fact!),
                    icon: Icons.link,
                    tap: choose,
                  ),
                  ?fieldHint('items[0].fact_id'),
                ] else if (!incoming) ...[
                  const Label('Категория покупки'),
                  PickField(
                    text: category?.name ?? 'Выбрать категорию',
                    icon: Icons.sell_outlined,
                    tap: () async {
                      final c = await pickCategory(
                        context,
                        categories,
                        selected: category?.id,
                      );
                      if (mounted && c != null) {
                        changeField(() {
                          category = c;
                        });
                      }
                    },
                  ),
                  ?fieldHint('items[0].category', nested: true),
                  ModelCategoryNotice(r, category),
                ] else ...[
                  ChoiceField(
                    'Вид поступления',
                    const {
                      '': 'Выберите вид поступления',
                      'CARD_REFUND': 'Возврат покупки',
                      'DEBT_PAYMENT': 'Погашение карты',
                    },
                    kind,
                    (v) => changeField(() {
                      kind = v;
                      clearMatch();
                    }),
                  ),
                  gap,
                  ?fieldHint('items[0].kind'),
                  if (kind == 'CARD_REFUND') ...[
                    PickField(
                      text: fact == null
                          ? 'Выбрать покупку в истории'
                          : describe(fact!),
                      icon: Icons.receipt_long_outlined,
                      tap: choose,
                    ),
                    ?fieldHint('items[0].purchase_id'),
                    ?fieldHint('items[0].refund_parts', nested: true),
                    if (parts == null) ...[
                      gap,
                      const Label('Или номер строки покупки в этом файле'),
                      TextFormField(
                        controller: number,
                        keyboardType: TextInputType.number,
                      ),
                      ?fieldHint('items[0].purchase_number'),
                      smallGap,
                      const Text(
                        'Покупка должна быть в более ранней строке этой карты.',
                        style: hint,
                      ),
                    ] else ...[
                      TextButton(
                        onPressed: () => changeField(clearMatch),
                        child: const Text('Выбрать строку из файла'),
                      ),
                      ...parts!.inputs,
                    ],
                  ] else if (kind == 'DEBT_PAYMENT') ...[
                    const Label('Счёт списания'),
                    PickField(
                      text: cash?.name ?? 'Выбрать счёт',
                      icon: Icons.account_balance_wallet_outlined,
                      tap: () async {
                        final a = await pickAccount(
                          context,
                          accounts,
                          heading: 'Счёт списания',
                          selected: cash?.id,
                        );
                        if (mounted && a != null) {
                          changeField(() {
                            cash = a;
                          });
                        }
                      },
                    ),
                    ?fieldHint('items[0].account_id'),
                    ?fieldHint('items[0].debt_revision'),
                    if (card.schedule.items.any((r) => r.unpaid)) ...[
                      gap,
                      ChoiceField(
                        'Минимальный платёж',
                        {
                          '': 'Без привязки',
                          for (final row in card.schedule.items)
                            if (row.unpaid)
                              row.id:
                                  '${localDay(row.due)} · ${rub(row.remaining)}',
                        },
                        installment,
                        (v) => changeField(() => installment = v),
                      ),
                    ],
                    gap,
                    ?fieldHint('items[0].installment_id'),
                    const Label('Парная строка списания · необязательно'),
                    TextFormField(
                      controller: pair,
                      keyboardType: TextInputType.number,
                    ),
                    ?fieldHint('items[0].pair_number'),
                    smallGap,
                    const Text(
                      'Если в файле есть списание с денежного счёта, укажите его номер для одного общего платежа.',
                      style: hint,
                    ),
                    gap,
                    const Text('Состав платежа', style: section),
                    ...split.inputs(),
                    ?fieldHint('items[0].split', nested: true),
                  ],
                ],
                gap,
                if (error != null) ...[Notice(error!), gap],
                Primary('Проверить решение', save, busy: busy),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
