import 'package:material_ui/material_ui.dart' hide Page;

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/calendar_models.dart';
import '../../core/network/history_filter.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/date_field.dart';
import '../../core/ui/field_feedback.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/paged_list.dart';
import '../../core/ui/style.dart';
import '../history/operation_tile.dart';
import 'calendar_ui.dart' show remainingLabel;
import 'plan_fields.dart';

class OperationPicker extends StatefulWidget {
  OperationPicker(this.api, Occurrence event, this.catalog, {super.key})
    : name = event.name,
      direction = event.direction,
      remaining = event.remaining,
      allowed = ((op) =>
          !event.matches.any((m) => m.id == op.id) &&
          (event.estimated || kopecks(op.amount) <= kopecks(event.remaining)));
  const OperationPicker.debt(
    this.api,
    this.catalog,
    this.name,
    this.allowed, {
    super.key,
  }) : direction = 'EXPENSE',
       remaining = null;
  final FinanceApi api;
  final String name, direction;
  final String? remaining;
  final bool Function(Operation) allowed;
  final CalendarCatalog catalog;
  @override
  State<OperationPicker> createState() => _OperationPickerState();
}

class _OperationPickerState extends State<OperationPicker> {
  final search = TextEditingController();
  String query = '';
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<Page<Operation>> fetch(String? cursor) async {
    final page = await widget.api.operations(
      filter: HistoryFilter(kind: widget.direction),
      cursor: cursor,
      search: query,
    );
    return Page([
      for (final op in page.items)
        if (op.kind == widget.direction &&
            const {'MANUAL', 'IMPORT'}.contains(op.source) &&
            op.occurrenceId == null &&
            widget.allowed(op))
          op,
    ], page.next);
  }

  void apply() => setState(() => query = search.text.trim());

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Выбор операции')),
    body: Body(
      children: [
        Text(widget.name, style: section),
        if (widget.remaining != null)
          Text(
            '${widget.direction == "INCOME" ? "Осталось получить" : "Осталось оплатить"} ${rub(widget.remaining!)}',
            style: const TextStyle(color: pine, fontWeight: FontWeight.w700),
          ),
        const SizedBox(height: 8),
        const Text(
          'Выберите операцию целиком. Она уже учтена в балансе. Показаны подходящие операции без связи с календарём.',
          style: TextStyle(color: muted),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: search,
          onSubmitted: (_) => apply(),
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: widget.direction == 'INCOME'
                ? 'Комментарий или отправитель'
                : 'Комментарий или продавец',
            suffixIcon: IconButton(
              tooltip: 'Найти',
              icon: const Icon(Icons.search),
              onPressed: apply,
            ),
          ),
        ),
        const SizedBox(height: 16),
        PagedList<Operation>(
          key: ValueKey(query),
          fetch: fetch,
          empty: const Text('Подходящих операций нет.'),
          item: (op) => OperationTile(
            op,
            accounts: widget.catalog.accounts,
            onTap: () => Navigator.pop(context, op),
          ),
        ),
      ],
    ),
  );
}

class PaymentScreen extends StatefulWidget {
  const PaymentScreen(
    this.api,
    this.calendar,
    this.event,
    this.catalog, {
    this.existing,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final Occurrence event;
  final CalendarCatalog catalog;
  final Operation? existing;
  @override
  State<PaymentScreen> createState() => _PaymentScreenState();
}

class _PaymentScreenState extends State<PaymentScreen>
    with FieldFeedback<PaymentScreen> {
  final form = GlobalKey<FormState>();
  Occurrence get event => widget.event;
  DateTime get today => widget.calendar.today;
  late final amount = TextEditingController(
    text: event.remaining.replaceAll('.', ','),
  );
  late final total = TextEditingController(
    text: event.planned.replaceAll('.', ','),
  );
  late Account? account = widget.catalog
      .active(today)
      .where((a) => a.id == event.accountId)
      .firstOrNull;
  late Category? category = widget.catalog
      .choices(event.direction)
      .where((c) => c.id == event.categoryId)
      .firstOrNull;
  late DateTime date = clampDate(event.due);
  String? error;

  DateTime clampDate(DateTime day) {
    if (day.isAfter(today)) return today;
    if (account?.openingDate.isAfter(day) == true) return account!.openingDate;
    return day;
  }

  @override
  void dispose() {
    amount.dispose();
    total.dispose();
    super.dispose();
  }

  Future<void> save() async {
    FocusScope.of(context).unfocus();
    setState(() => error = null);
    if (!form.currentState!.validate()) return;
    final op = widget.existing;
    final actual = op?.amount ?? decimal(amount.text)!;
    final plan = event.estimated ? decimal(total.text)! : event.planned;
    final adjusted = plan == event.planned ? null : plan;
    final left = kopecks(plan) - kopecks(event.paid) - kopecks(actual);
    if (left.isNegative) {
      setState(
        () => error = event.estimated
            ? 'Общая сумма должна покрывать все оплаты, включая эту.'
            : 'Сумма превышает остаток по событию.',
      );
      return;
    }
    final selected = account;
    final classification = category;
    if (op == null && (selected == null || classification == null)) {
      setState(() => error = 'Выберите счёт и категорию для операции.');
      return;
    }
    final booked = op?.date ?? date;
    final action = op != null
        ? 'Привязать'
        : event.income
        ? 'Записать доход'
        : 'Записать расход';
    String describe(Map<String, Account> current) {
      final selected = current[account?.id];
      final balance = op == null
          ? previewBalance(selected!.balance, actual, !event.income)
          : null;
      return [
        event.name,
        if (!DateUtils.isSameDay(booked, event.due))
          'По плану · ${localDay(event.due)}',
        '${booked.isBefore(event.due) ? "Досрочно" : "Фактически"} · ${localDay(booked)} · ${rub(actual)}',
        if (op == null) ...[
          '${selected!.name} · ${classification!.name}',
          '\n${selected.kind == AccountKind.debit ? "На карте" : "На счёте"} после ${event.income ? "зачисления" : "списания"} ${rub(balance!)}',
          if (balance.startsWith('-')) 'Отрицательный остаток',
        ] else ...[
          widget.catalog.accounts[op.accountId]?.name ?? 'Счёт',
          if (op.note.isNotEmpty) op.note,
          '\nБаланс не изменится. Новая операция не создаётся.',
        ],
        if (adjusted != null) '\nИтог по событию  ${rub(adjusted)}',
        left == BigInt.zero
            ? '\nСобытие будет выполнено полностью.'
            : '\n${remainingLabel(event)} ${rub(fromKopecks(left))}',
      ].join('\n');
    }

    final result = await review(
      context,
      '$action?',
      describe(widget.catalog.accounts),
      action,
      (key, token) async {
        if (op != null) {
          await widget.api.matchOccurrence(
            event,
            op.id,
            key,
            adjusted: adjusted,
          );
        } else {
          await widget.api.confirmOccurrence(
            event,
            accountId: selected!.id,
            category: classification,
            day: isoDay(date),
            amount: actual,
            key: key,
            adjusted: adjusted,
            confirmation: token,
          );
        }
      },
      cash: op != null
          ? null
          : CashContext(
              widget.api,
              describe,
              onAlternative: event.income
                  ? null
                  : (a) => changeField(() {
                      widget.catalog.accounts[a.id] = a;
                      account = a;
                      date = clampDate(date);
                    }),
            ),
      onInvalid: showIssues,
      accounts: {for (final a in widget.catalog.accounts.values) a.id: a.name},
    );
    if (mounted && result != ReviewResult.cancelled) {
      Navigator.pop(context, result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final op = widget.existing;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          op != null
              ? 'Привязка операции'
              : event.income
              ? 'Фактический доход'
              : 'Фактическая оплата',
        ),
      ),
      body: Body(
        children: [
          Form(
            key: form,
            onChanged: clearIssues,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Panel(
                  children: [
                    Text(event.name, style: section),
                    Text(
                      'По плану на ${localDay(event.due)} · ${rub(event.planned)}',
                      style: const TextStyle(color: muted),
                    ),
                    if ((op?.date ?? date).isBefore(event.due))
                      Text(
                        'Досрочная запись · ${localDay(op?.date ?? date)}',
                        style: const TextStyle(color: muted),
                      ),
                    const SizedBox(height: 8),
                    Text(
                      '${remainingLabel(event)} ${rub(event.remaining)}',
                      style: section.copyWith(color: pine),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (op != null) ...[
                  const Label('Операция из истории'),
                  OperationTile(
                    op,
                    accounts: widget.catalog.accounts,
                    onTap: null,
                  ),
                  ?fieldHint('operation_id'),
                  const Text(
                    'Привязка не меняет баланс счёта.',
                    style: TextStyle(color: muted),
                  ),
                ] else ...[
                  Label(event.income ? 'Получено' : 'Сумма платежа'),
                  AmountField(amount),
                  ?fieldHint('amount'),
                  const SizedBox(height: 6),
                  const Text(
                    'Можно указать часть суммы.',
                    style: TextStyle(color: muted),
                  ),
                  const SizedBox(height: 16),
                  PlanFields(
                    catalog: widget.catalog,
                    asOf: today,
                    direction: event.direction,
                    account: account,
                    category: category,
                    onAccount: (v) => changeField(() {
                      account = v;
                      date = clampDate(date);
                    }),
                    onCategory: (v) => changeField(() => category = v),
                  ),
                  ?fieldHint('account_id'),
                  ?fieldHint('category', nested: true),
                  const SizedBox(height: 16),
                  const Label('Дата операции'),
                  DateField(
                    date,
                    (v) => changeField(() => date = v),
                    today: today,
                    first: account?.openingDate,
                  ),
                  ?fieldHint('business_date'),
                ],
                if (event.estimated) ...[
                  const SizedBox(height: 18),
                  const Label('Итоговая сумма события'),
                  AmountField(total),
                  ?fieldHint('adjusted_amount'),
                  const SizedBox(height: 6),
                  const Text(
                    'Уточните общую сумму с учётом всех оплат. Другие даты и шаблон сохранят прежнюю сумму.',
                    style: TextStyle(color: muted),
                  ),
                ],
                const SizedBox(height: 20),
                if (error != null) Notice(error!),
                Primary(
                  op != null
                      ? 'Проверить привязку'
                      : event.income
                      ? 'Проверить доход'
                      : 'Проверить оплату',
                  save,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
