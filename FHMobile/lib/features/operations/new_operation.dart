import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/errors.dart';
import '../../core/network/models.dart';
import '../../core/network/operation_input.dart';
import '../../core/ui/command.dart';
import '../../core/ui/date_field.dart';
import '../../core/ui/field_feedback.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/paged_list.dart';
import '../../core/ui/style.dart';
import '../calendar/occurrence_screen.dart';
import '../debts/linked_records.dart';
import 'allocation_fields.dart';
import 'category_lookup.dart';
import 'preview.dart';
import 'operation_actions.dart';

class NewOperation extends StatefulWidget {
  const NewOperation(
    this.api,
    this.account, {
    required this.kind,
    required this.calendar,
    this.operationId,
    super.key,
  });
  final FinanceApi api;
  final Account? account;
  final String kind;
  final String? operationId;
  final BusinessCalendar calendar;

  @override
  State<NewOperation> createState() => _NewOperationState();
}

typedef _Data = ({
  Operation? old,
  Operation? purchase,
  Map<String, Account> accounts,
  List<Category> categories,
});

class _NewOperationState extends State<NewOperation> {
  late Future<_Data> data = load();

  Future<_Data> load() async {
    final old = widget.operationId == null
        ? null
        : await widget.api.operation(widget.operationId!);
    final purchase = old?.purchaseId == null
        ? null
        : await widget.api.operation(old!.purchaseId!);
    final kind = old?.kind ?? widget.kind;
    final accounts = await widget.api.accountChoices();
    final categories =
        (kind == 'INCOME' || kind == 'EXPENSE') &&
            old?.editable != false &&
            old?.hasRefunds != true
        ? (await widget.api.categories()).where((c) => c.kind == kind).toList()
        : <Category>[];
    return (
      old: old,
      purchase: purchase,
      accounts: {for (final a in accounts) a.id: a},
      categories: categories,
    );
  }

  void reload() => setState(() {
    data = load();
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        widget.operationId == null ? operationLabel(widget.kind) : 'Операция',
      ),
    ),
    body: FutureBuilder(
      future: data,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Body(
            children: [
              Notice((snapshot.error as ApiError).message, retry: reload),
            ],
          );
        }
        return _Editor(
          widget,
          snapshot.requireData,
          reload,
          key: ObjectKey(data),
        );
      },
    ),
  );
}

class _Editor extends StatefulWidget {
  const _Editor(this.entry, this.data, this.reload, {super.key});
  final NewOperation entry;
  final _Data data;
  final VoidCallback reload;
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> with FieldFeedback<_Editor> {
  final form = GlobalKey<FormState>();
  Operation? get old => widget.data.old;
  Map<String, Account> get accounts => widget.data.accounts;
  FinanceApi get api => widget.entry.api;
  String get kind => old?.kind ?? widget.entry.kind;
  bool get transfer => kind == 'TRANSFER';
  bool get classified => kind == 'EXPENSE' || kind == 'INCOME';
  DateTime get today => widget.entry.calendar.today;
  late String from = old?.accountId ?? widget.entry.account!.id;
  late String? to = old?.targetId;
  late DateTime date = old?.date ?? today;
  late final amount = TextEditingController(
    text: old?.amount.replaceAll('.', ','),
  );
  late final note = TextEditingController(text: old?.note);
  late final merchant = TextEditingController(text: old?.merchant);
  late final mcc = TextEditingController(text: old?.mcc);
  late final parts = old == null
      ? [PartDraft()]
      : old!.allocations.map(PartDraft.new).toList();
  String? error;
  bool comparing = false;

  @override
  void dispose() {
    for (final controller in [
      amount,
      note,
      merchant,
      mcc,
      ...parts.map((p) => p.amount),
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  List<Account> get active => accounts.values
      .where((a) => !a.archived && !a.openingDate.isAfter(today))
      .toList();
  bool get archived =>
      accounts[from]?.archived == true || accounts[to]?.archived == true;
  bool get fixedMoney => archived || old?.hasRefunds == true;
  DateTime get first {
    final start = accounts[from]!.openingDate;
    final end = accounts[to]?.openingDate;
    final opening = end != null && end.isAfter(start) ? end : start;
    final bought = widget.data.purchase?.date;
    return bought != null && bought.isAfter(opening) ? bought : opening;
  }

  Future<void> choose(bool target) async {
    final other = target ? from : to;
    final choice = await pickAccount(
      context,
      active.where((v) => v.id != other),
      heading: target
          ? 'Куда зачислить'
          : transfer
          ? 'Откуда списать'
          : 'Выберите счёт',
      selected: target ? to : from,
    );
    if (choice == null || !mounted) return;
    changeField(() {
      if (target) {
        to = choice.id;
      } else {
        from = choice.id;
      }
      error = null;
    });
  }

  Widget accountField(bool target) {
    final a = accounts[target ? to : from];
    return PickField(
      text: a == null ? 'Выберите счёт' : '${a.name} · ${rub(a.balance)}',
      hint: a == null,
      icon: target
          ? Icons.south_west_rounded
          : Icons.account_balance_wallet_outlined,
      tap: () => choose(target),
    );
  }

  void invalid(String message) => setState(() => error = message);

  Future<void> conflict() async {
    if (old == null) {
      invalid('Не удалось сохранить операцию. Обновите список счетов.');
      return;
    }
    setState(() => comparing = true);
    try {
      final current = await api.operation(old!.id);
      if (!mounted) return;
      setState(() => comparing = false);
      final replace = await confirm(
        context,
        'Операция изменилась',
        'Сейчас на сервере · версия ${current.revision}\n${operationSummary(current, accounts)}\n\n'
            'Загрузить эту версию вместо ваших несохранённых правок?',
        'Загрузить',
      );
      if (!mounted) return;
      if (replace) {
        widget.reload();
      } else {
        invalid('Правки не сохранены. На сервере уже есть другая версия.');
      }
    } on ApiError catch (e) {
      if (mounted) invalid(e.message);
    } finally {
      if (mounted) setState(() => comparing = false);
    }
  }

  Future<void> submit() async {
    setState(() => error = null);
    if (!form.currentState!.validate()) return;
    if (transfer && (to == null || to == from)) {
      return invalid('Выберите другой счёт для зачисления.');
    }
    if (!fixedMoney && (date.isBefore(first) || date.isAfter(today))) {
      return invalid(
        'Выберите дату с ${localDay(first)} по ${localDay(today)}.',
      );
    }
    final value = decimal(amount.text)!;
    final allocations = <Allocation>[];
    if (classified) {
      if (parts.any((part) => part.category == null)) {
        return invalid('Укажите категорию для каждой части.');
      }
      for (final part in parts) {
        allocations.add(part.build(parts.length == 1 ? value : null));
      }
      final sum = allocations.fold(
        BigInt.zero,
        (v, a) => v + kopecks(a.amount),
      );
      if (sum != kopecks(value)) {
        return invalid(
          'Сумма частей ${rub(fromKopecks(sum))} должна совпадать с расходом ${rub(value)}.',
        );
      }
    }
    final input = OperationInput(
      kind: kind,
      accountId: from,
      targetId: to,
      amount: value,
      day: isoDay(date),
      note: note.text.trim(),
      merchant: merchant.text.trim(),
      mcc: mcc.text.trim(),
      allocations: allocations,
    );
    if (old != null && input.toJson(old).length == 1) {
      return invalid('Вы ничего не изменили.');
    }
    late Operation saved;
    final result = await review(
      context,
      old != null
          ? 'Сохранить изменения?'
          : transfer
          ? 'Записать перевод?'
          : 'Записать ${operationLabel(kind).toLowerCase()}?',
      operationReview(input, accounts, old),
      old == null ? 'Записать' : 'Сохранить',
      (key, token) async {
        saved = await api.saveOperation(
          input,
          key: key,
          previous: old,
          confirmation: token,
        );
      },
      accounts: {for (final a in accounts.values) a.id: a.name},
      cash: CashContext(
        api,
        (current) => operationReview(input, current, old),
        onAlternative: old == null && (kind == 'EXPENSE' || transfer)
            ? (a) => changeField(() {
                accounts[a.id] = a;
                from = a.id;
              })
            : null,
      ),
      onInvalid: showIssues,
    );
    if (!mounted) return;
    if (result == ReviewResult.conflict) return conflict();
    if (result != ReviewResult.cancelled) {
      final message = result == ReviewResult.saved
          ? [
              transfer ? 'Перевод сохранён' : 'Операция сохранена',
              if (transfer)
                for (final row in saved.balances.entries)
                  '${accounts[row.key]?.name ?? 'Счёт'} · ${rub(row.value)}',
            ].join('\n')
          : 'Проверьте историю перед повторным вводом операции.';
      Navigator.pop(context, message);
    }
  }

  Future<void> openRefund(Operation op) async {
    final message = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => NewOperation(
          api,
          accounts[op.accountId],
          calendar: widget.entry.calendar,
          kind: op.kind,
          operationId: op.id,
        ),
      ),
    );
    if (mounted && message != null) Navigator.pop(context, message);
  }

  Widget history(Operation original) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    title: const Text('История изменений'),
    children: [
      PagedList<OperationRevision>(
        fetch: (cursor) => api.revisions(original.id, cursor),
        item: (v) => ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text('Версия ${v.after.revision} · ${v.label}'),
          subtitle: Text(DateFormat('dd.MM.yyyy, HH:mm').format(v.created)),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (v.before case final previous?) ...[
              const Label('Было'),
              Text(operationSummary(previous, accounts)),
              const SizedBox(height: 12),
              const Label('Стало'),
            ],
            Text(operationSummary(v.after, accounts)),
            const SizedBox(height: 12),
            SelectableText(
              'ID пользователя · ${v.actor}',
              style: const TextStyle(color: muted, fontSize: 12),
            ),
            const SizedBox(height: 12),
          ],
        ),
        empty: const Text('История пуста'),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final original = old;
    final missing =
        accounts[from] == null || (to != null && accounts[to] == null);
    if (original != null && (!original.editable || missing)) {
      return Body(
        children: [
          Panel(
            children: [
              Text(operationSummary(original, accounts), style: section),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            original.source == 'DEBT'
                ? 'Операция связана с долгом. Здесь доступен только просмотр.'
                : 'Корректировка или недоступный счёт. Изменить операцию здесь нельзя.',
          ),
          if (original.debtId case final String id) ...[
            const SizedBox(height: 14),
            Primary('Открыть историю долга', () async {
              final result = await Navigator.push<ReviewResult>(
                context,
                MaterialPageRoute(
                  builder: (_) => LinkedRecords(
                    api,
                    widget.entry.calendar,
                    id,
                    original.id,
                  ),
                ),
              );
              if (context.mounted && result != null) {
                Navigator.pop(
                  context,
                  result == ReviewResult.saved
                      ? 'История обновлена'
                      : 'Проверьте историю долга.',
                );
              }
            }),
          ] else
            history(original),
          if (!missing && original.source != 'DEBT')
            DeleteOperation(api, original, accounts, conflict),
          if (error != null) Notice(error!),
        ],
      );
    }
    if (missing || (original == null && (archived || first.isAfter(today)))) {
      return Body(
        children: [
          Notice('Счёт недоступен для новых операций.', retry: widget.reload),
        ],
      );
    }
    if (transfer && active.length < 2 && original == null) {
      return const Body(
        children: [
          Notice(
            'Для перевода нужен второй активный счёт. Добавьте его на экране «Мои финансы».',
          ),
        ],
      );
    }
    return Form(
      key: form,
      onChanged: clearIssues,
      child: Body(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (original != null) ...[
                Panel(
                  children: [
                    Text(
                      '${original.label} · ${rub(original.amount)}',
                      style: section,
                    ),
                    Text(
                      '${localDay(original.date)} · ${original.source == 'IMPORT' ? 'Из выписки' : 'Ручной ввод'} · Версия ${original.revision}',
                      style: const TextStyle(color: muted),
                    ),
                    if (original.occurrenceId case final eventId?) ...[
                      const Text(
                        'Изменение суммы обновит остаток по событию.',
                        style: TextStyle(color: muted),
                      ),
                      TextButton.icon(
                        icon: const Icon(Icons.calendar_month_outlined),
                        label: const Text('Событие календаря'),
                        onPressed: () async {
                          var changed = false;
                          await Navigator.push<void>(
                            context,
                            MaterialPageRoute(
                              builder: (_) => OccurrenceScreen(
                                api,
                                widget.entry.calendar,
                                eventId,
                                onChanged: () => changed = true,
                              ),
                            ),
                          );
                          if (mounted && changed) widget.reload();
                        },
                      ),
                    ],
                    history(original),
                    if (kind == 'EXPENSE')
                      PurchaseActions(
                        api,
                        original,
                        accounts,
                        widget.entry.calendar,
                        openRefund,
                      ),
                    if (widget.data.purchase case final purchase?)
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: const Text('Исходная покупка'),
                        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(operationSummary(purchase, accounts)),
                          const SizedBox(height: 12),
                        ],
                      ),
                  ],
                ),
                const SizedBox(height: 20),
                const Text('Редактирование', style: section),
                const SizedBox(height: 16),
              ],
              if (fixedMoney) ...[
                Text(operationSummary(original!, accounts)),
                const SizedBox(height: 10),
                Notice(
                  archived
                      ? 'Счёт в архиве. Сумма, дата и счета зафиксированы.'
                      : 'У покупки есть возвраты. Можно изменить комментарий.',
                ),
              ] else ...[
                Label(transfer ? 'Откуда' : 'Счёт'),
                accountField(false),
                ?fieldHint('account_id'),
                if (transfer) ...[
                  Row(
                    children: [
                      const Expanded(child: Label('Куда')),
                      IconButton(
                        tooltip: 'Поменять счета местами',
                        icon: const Icon(Icons.swap_vert_rounded),
                        onPressed: to == null
                            ? null
                            : () => changeField(() {
                                final was = from;
                                from = to!;
                                to = was;
                              }),
                      ),
                    ],
                  ),
                  accountField(true),
                  ?fieldHint('target_account_id'),
                  const SizedBox(height: 10),
                  const Text(
                    'Перемещение между своими счетами. Доходы и расходы не изменятся.',
                    style: TextStyle(color: muted),
                  ),
                ],
                const SizedBox(height: 20),
                const Label('Сумма'),
                if (kind == 'REFUND')
                  Text('${rub(original!.amount)} · Сумма возврата фиксирована')
                else
                  AmountField(amount),
                ?fieldHint('amount'),
                const SizedBox(height: 20),
                Label('Дата операции · ${widget.entry.calendar.name}'),
                DateField(
                  date,
                  (day) => changeField(() {
                    date = day;
                  }),
                  today: today,
                  first: first,
                ),
                ?fieldHint('business_date'),
              ],
              if (classified && original?.hasRefunds != true) ...[
                const SizedBox(height: 20),
                AllocationFields(
                  parts: parts,
                  categories: widget.data.categories,
                  expense: kind == 'EXPENSE',
                  onChanged: () => changeField(() {
                    error = null;
                  }),
                  errorFor: (path) => fieldHint(path, nested: true),
                ),
                ?fieldHint('category', nested: true),
                ?fieldHint('allocations'),
                if (kind == 'INCOME') ...[
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: merchant,
                    maxLength: 150,
                    decoration: const InputDecoration(
                      labelText: 'Отправитель дохода',
                      hintText: 'Необязательно',
                    ),
                  ),
                ] else
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: const Text('Данные продавца'),
                    maintainState: true,
                    children: [
                      TextFormField(
                        controller: merchant,
                        maxLength: 150,
                        decoration: const InputDecoration(
                          labelText: 'Продавец',
                        ),
                      ),
                      TextFormField(
                        controller: mcc,
                        maxLength: 4,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Код продавца (MCC)',
                        ),
                        validator: validateMcc,
                      ),
                      const MerchantCodeHelp(),
                    ],
                  ),
              ],
              if (classified) ...[?fieldHint('merchant'), ?fieldHint('mcc')],
              const SizedBox(height: 20),
              const Label('Комментарий'),
              TextFormField(
                controller: note,
                maxLength: 500,
                decoration: const InputDecoration(hintText: 'Необязательно'),
              ),
              ?fieldHint('description'),
              if (classified &&
                  original?.hasRefunds != true &&
                  parts.length == 1 &&
                  parts.single.category == null)
                CategoryLookup(
                  api,
                  kind: kind,
                  categories: widget.data.categories,
                  merchant: merchant,
                  description: note,
                  mcc: mcc,
                  onSelected: (choice) => setState(() {
                    parts.single
                      ..category = choice
                      ..necessary = choice.necessary;
                    error = null;
                  }),
                ),
              if (error != null) Notice(error!),
              const SizedBox(height: 18),
              Primary(
                original != null
                    ? 'Проверить изменения'
                    : transfer
                    ? 'Проверить перевод'
                    : 'Проверить операцию',
                submit,
                busy: comparing,
              ),
              if (original != null)
                DeleteOperation(api, original, accounts, conflict),
            ],
          ),
        ],
      ),
    );
  }
}
