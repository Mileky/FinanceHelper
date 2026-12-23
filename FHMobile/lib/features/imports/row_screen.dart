import 'package:material_ui/material_ui.dart';

import '../debts/debt_records.dart';
import '../debts/debt_ui.dart' show splitText;
import '../operations/new_operation.dart';
import 'decision_screen.dart';
import 'card_decision.dart';
import 'import_ui.dart';
import 'matches.dart';
import 'transfer_review.dart';

class RowScreen extends StatefulWidget {
  const RowScreen(
    this.api,
    this.calendar,
    this.batch,
    this.row,
    this.catalog, {
    this.cards = const {},
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final ImportBatch batch;
  final ImportRow row;
  final CalendarCatalog catalog;
  final Map<String, String> cards;
  @override
  State<RowScreen> createState() => _RowScreenState();
}

class _RowScreenState extends State<RowScreen> {
  ImportRow get r => widget.row;
  String? error;
  bool busy = false;
  Future<void> decide(String action) async {
    final skip = action == 'SKIP';
    final result = await review(
      context,
      skip ? 'Пропустить строку?' : 'Оставить на проверке?',
      '№${r.number} · ${rowAmount(r)}\n${skip ? 'Вернуть строку в этот импорт не получится.' : 'Решение будет снято до следующей проверки.'}${r.pair == null ? '' : '\nСвязь со строкой №${r.pair} будет снята.'}',
      skip ? 'Пропустить' : 'Отложить',
      (key, _) async {
        await widget.api.decideImport(widget.batch, [
          {'number': r.number, 'action': action},
        ], key);
      },
      destructive: skip,
    );
    if (mounted) finishReview(context, result);
  }

  Future<void> editCard(bool link, {bool choose = false}) => guard(() async {
    final card = choose || r.cardId == null
        ? await pickImportCard(context, widget.api, selected: r.cardId)
        : await widget.api.debt(r.cardId!);
    if (!mounted || card == null) return;
    if (!card.card ||
        card.closed ||
        card.opening.isAfter(widget.calendar.today)) {
      throw const ApiError('FINANCE_ARCHIVED', status: 409);
    }
    final result = await pushImport<ReviewResult>(
      context,
      CardDecision(
        widget.api,
        widget.calendar,
        widget.batch,
        r,
        widget.catalog,
        card,
        link: link,
      ),
    );
    if (mounted && result != null) finishReview(context, result);
  });

  Future<void> selectTransfer(TransferOption option) => guard(() async {
    final source = r.number == option.fromNumber
        ? r
        : await widget.api.importRow(widget.batch.id, option.fromNumber);
    if (!mounted) return;
    if (source == null ||
        !source.editable ||
        source.direction != 'EXPENSE' ||
        source.accountId != option.from.id ||
        source.amount != r.amount ||
        source.day != r.day) {
      throw const ApiError('CONFLICT', status: 409);
    }
    await edit(false, source: source, transfer: option);
  });

  Future<void> edit(
    bool link, {
    bool cash = false,
    ImportRow? source,
    TransferOption? transfer,
  }) async {
    if (r.cardId != null && !cash) return editCard(link);
    final result = await pushImport<ReviewResult>(
      context,
      DecisionScreen(
        widget.api,
        widget.calendar,
        widget.batch,
        source ?? r,
        widget.catalog,
        link: link,
        transfer: transfer,
      ),
    );
    if (result != null && mounted) finishReview(context, result);
  }

  Future<void> approveReduction() async {
    final changes = (r.reduction!['reductions'] as List).cast<Json>();
    final names = <String, String>{};
    if (changes.any((c) => c['goal_id'] != null)) {
      for (final g in await widget.api.goals()) {
        names[g.id] = g.name;
      }
      if (!mounted) return;
    }
    final detail = changes
        .map(
          (c) =>
              '${accountName(widget.catalog, c['account_id'])} · ${c['goal_id'] == null ? 'Подушка' : names[c['goal_id']] ?? 'Цель ${c['goal_id']}'}\n${rub(c['before'])} → ${rub(c['after'])}\nОстаток счёта ${rub(c['balance_after'])}',
        )
        .join('\n\n');
    final result = await review(
      context,
      'Разрешить уменьшение накоплений?',
      '$detail\n\nПосле этого отдельно подтвердите импорт.',
      'Разрешить',
      (key, _) async {
        await widget.api.decideImport(widget.batch, [
          {
            ...r.decision,
            'action': 'CREATE',
            'allocation_confirmation': r.reduction!['confirmation_token'],
          },
        ], key);
      },
      destructive: true,
    );
    if (mounted) finishReview(context, result);
  }

  Future<void> checkPair(int n) async {
    await guard(() async {
      final pair = await widget.api.importRow(widget.batch.id, n);
      if (pair == null) throw const ApiError('NOT_FOUND');
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            scrollable: true,
            title: Text('Строка №$n'),
            content: Text(
              '${rowDate(pair)} · ${rowAmount(pair)}\n${sourceName(pair, widget.catalog, widget.cards)}\n${pair.description}\n${rowLabels[pair.status]}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Закрыть'),
              ),
            ],
          ),
        );
      }
    });
  }

  Future<void> guard(Future<void> Function() task) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await task();
    } on ApiError catch (e) {
      if (mounted) setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> openFact() async {
    final id = r.factId!;
    await guard(() async {
      if (r.cardId != null) {
        final debt = await widget.api.debt(r.cardId!);
        if (!mounted) return;
        final result = await pushImport<ReviewResult>(
          context,
          RecordsScreen(
            widget.api,
            debt,
            calendar: widget.calendar,
            focusId: id,
          ),
        );
        if (mounted && result != null) finishReview(context, result);
        return;
      }
      Operation? op;
      if (r.kind != 'DEBT_PAYMENT') {
        try {
          op = await widget.api.operation(id);
        } on ApiError catch (e) {
          if (e.status != 404 && e.code != 'NOT_FOUND') rethrow;
        }
      }
      if (!mounted) return;
      if (op != null) {
        final message = await pushImport<String>(
          context,
          NewOperation(
            widget.api,
            widget.catalog.accounts[op.accountId],
            kind: op.kind,
            calendar: widget.calendar,
            operationId: id,
          ),
        );
        if (mounted && message != null) Navigator.pop(context);
        return;
      }
      final m = await widget.api.paymentById(id);
      if (!mounted) return;
      final show = await confirm(
        context,
        'Платёж по долгу',
        paymentSummary(m),
        'История долга',
      );
      if (mounted && show) {
        final debt = await widget.api.debt(m.debtId);
        if (!mounted) return;
        await pushImport<void>(
          context,
          RecordsScreen(
            widget.api,
            debt,
            calendar: widget.calendar,
            focusId: id,
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final d = r.decision, raw = r.original, c = widget.catalog;
    final canEdit = r.editable && widget.batch.editable;
    final pairs = {
      ?r.pair,
      for (final x in r.candidates)
        if (x['number'] != null &&
            (r.transfer == null || x['kind'] != 'POSSIBLE_TRANSFER'))
          x['number'] as int,
    };
    final suggestions = {
      for (final x in r.candidates)
        if (x['id'] != null)
          switch (x['kind']) {
            'CATEGORY' => c.categories[x['id']]?.name ?? 'Категория',
            'DEBT_PAYMENT' => 'Ранее внесённый платёж по долгу',
            'INSTALLMENT' => 'Взнос из графика долга',
            'OCCURRENCE' => 'Плановое событие календаря',
            'CARD_ORIGINAL' => 'Исходная покупка по карте',
            'CARD_PURCHASE' => 'Покупка по карте',
            'CARD_REFUND' => 'Возврат по карте',
            'PURCHASE' => 'Покупка для возврата',
            'TRANSFER' => 'Перевод между счетами',
            'EXACT' || 'EXTERNAL_ID' => 'Ранее импортированная операция',
            _ => 'Операция в истории',
          },
    };
    return Scaffold(
      appBar: AppBar(title: Text('Строка №${r.number}')),
      body: AbsorbPointer(
        absorbing: busy,
        child: Body(
          children: [
            Panel(
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 4,
                  children: [
                    Text(rowKindLabel(r), style: section),
                    StateLabel(
                      rowLabels[r.status] ?? r.status,
                      statusColor(r.status),
                    ),
                  ],
                ),
                smallGap,
                Text(rowAmount(r), style: title),
                if (r.description.isNotEmpty) ...[
                  smallGap,
                  Text(r.description),
                ],
                const Divider(height: 22),
                Metric('Дата', rowDate(r)),
                Metric(
                  r.cardId == null ? 'Счёт' : 'Источник',
                  sourceName(r, c, widget.cards),
                ),
                if (r.purchaseNumber != null)
                  TextButton(
                    onPressed: () => checkPair(r.purchaseNumber!),
                    child: Text('Покупка из строки №${r.purchaseNumber}'),
                  ),
                if (d['target_account_id'] != null)
                  Metric('Второй счёт', accountName(c, d['target_account_id'])),
                if (r.categoryId != null)
                  Metric(
                    'Категория',
                    c.categories[r.categoryId]?.name ?? r.categoryId!,
                  ),
                if (categorySourceLabel(r) case final source?)
                  Metric('Источник категории', source),
                if (r.modelHint && r.modelVersion?.isNotEmpty == true)
                  Metric('Версия модели', r.modelVersion!),
                if (d['split'] != null) Text(splitText(d['split'])),
                if (d['action'] == 'LINK_EXISTING')
                  const Text(
                    'Связь без повторного движения денег.',
                    style: hint,
                  ),
                if (d['occurrence_id'] != null)
                  const Text('С привязкой к календарю.', style: hint),
                for (final e in const {
                  'account': 'Метка счёта',
                  'mcc': 'MCC',
                  'external_id': 'Внешний ID',
                }.entries)
                  if (raw[e.key] != null) Metric(e.value, raw[e.key]),
              ],
            ),
            gap,
            if (r.transfer case final transfer?) ...[
              TransferPanel(
                widget.api,
                widget.batch.id,
                r.number,
                transfer,
                c,
                onSelect: canEdit && !busy ? selectTransfer : null,
              ),
              gap,
            ],
            if (reasons(r).isNotEmpty) ...[
              Panel(
                color: mist,
                children: [
                  Text(
                    r.edited && r.error == null
                        ? 'При первичной проверке'
                        : 'Результат проверки',
                    style: section,
                  ),
                  for (final line in reasons(r)) ...[smallGap, Text(line)],
                  for (final s in suggestions) ...[
                    smallGap,
                    Text('• $s', style: hint),
                  ],
                  for (final n in pairs)
                    TextButton(
                      onPressed: () => checkPair(n),
                      child: Text('Сравнить со строкой №$n'),
                    ),
                ],
              ),
              gap,
            ],
            if (error != null) ...[Notice(error!), gap],
            if (busy && ModalRoute.isCurrentOf(context) == true)
              const LinearProgressIndicator(),
            if (r.factId != null) Primary('Открыть операцию', openFact),
            if (canEdit) ...[
              if (r.reduction != null) ...[
                Primary(
                  'Проверить уменьшение накоплений',
                  () => guard(approveReduction),
                ),
                gap,
              ],
              if (r.canCorrect) ...[
                if (r.candidates.any(
                  (x) =>
                      x['kind'] == 'DEBT_PAYMENT' ||
                      x['kind'] == 'OPERATION' ||
                      x['kind'] == 'SIMILAR' ||
                      x['kind'] == 'TRANSFER',
                ))
                  const Text(
                    'Если операция уже проведена, свяжите её с этой строкой. Создание новой операции изменит баланс повторно.',
                    style: hint,
                  ),
                gap,
                Primary(
                  'Связать с учтённой операцией',
                  () => edit(true),
                  icon: Icons.link,
                ),
                gap,
                OutlinedButton(
                  onPressed: () => edit(false),
                  child: Text(
                    r.status == 'READY'
                        ? 'Изменить решение'
                        : 'Настроить новую операцию',
                  ),
                ),
              ] else
                const Notice(
                  'Исправьте значение в исходном файле и загрузите выписку заново. Эту строку можно пропустить.',
                ),
              if (r.canCorrect)
                ExpansionTile(
                  title: const Text('Другой источник'),
                  children: [
                    if (r.cardId != null) ...[
                      TextButton(
                        onPressed: () => edit(false, cash: true),
                        child: const Text('Операция по денежному счёту'),
                      ),
                      TextButton(
                        onPressed: () => edit(true, cash: true),
                        child: const Text('Связать с операцией счёта'),
                      ),
                    ],
                    TextButton(
                      onPressed: () => editCard(false, choose: true),
                      child: const Text('Операция по кредитной карте'),
                    ),
                    TextButton(
                      onPressed: () => editCard(true, choose: true),
                      child: const Text('Связать с операцией карты'),
                    ),
                  ],
                ),
              if (r.status != 'NEEDS_REVIEW')
                TextButton(
                  onPressed: () => decide('NEEDS_FIX'),
                  child: const Text('Оставить на проверке'),
                ),
              TextButton(
                onPressed: () => decide('SKIP'),
                child: const Text(
                  'Пропустить строку',
                  style: TextStyle(color: danger),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
