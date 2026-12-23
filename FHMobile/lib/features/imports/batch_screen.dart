import 'dart:async';

import 'package:material_ui/material_ui.dart' hide Page;

import '../../core/network/models.dart' show Page;
import 'import_balances.dart';
import 'import_ui.dart';
import 'row_screen.dart';

class BatchScreen extends StatefulWidget {
  const BatchScreen(this.api, this.calendar, this.id, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  final String id;
  @override
  State<BatchScreen> createState() => _BatchScreenState();
}

class _BatchScreenState extends State<BatchScreen> {
  ImportBatch? batch;
  CalendarCatalog? catalog;
  Map<String, String> cards = {};
  Page<ImportRow>? page;
  Timer? timer;
  String? filter, error, notice;
  final cursors = <String?>[null];
  final selected = <int>{};
  int generation = 0;
  bool loading = false;
  final scroll = ScrollController();
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    timer?.cancel();
    scroll.dispose();
    super.dispose();
  }

  Future<void> load({
    bool poll = false,
    bool reset = false,
    ReviewResult? result,
  }) async {
    timer?.cancel();
    final seq = ++generation;
    if (reset) {
      cursors.length = 1;
      selected.clear();
    }
    setState(() {
      loading = true;
      error = null;
      notice = reviewNotice(result);
    });
    try {
      final api = widget.api;
      final b = await api.batch(widget.id);
      final c = poll && catalog != null
          ? catalog!
          : await api.calendarCatalog();
      if (!mounted || seq != generation) return;
      if (batch?.revision != b.revision) {
        selected.clear();
      }
      if (filter != null && b.count(filter!) == 0) {
        filter = null;
        cursors.length = 1;
      }
      if (batch?.processing == true && !b.processing) {
        filter = null;
        cursors.length = 1;
      }
      var p = await api.importRows(b.id, status: filter, cursor: cursors.last);
      if (!mounted || seq != generation) return;
      if (p.items.isEmpty && cursors.length > 1) {
        cursors.length = 1;
        p = await api.importRows(b.id, status: filter);
      }
      final ids = p.items.map((row) => row.cardId).whereType<String>().toSet();
      if (ids.any((id) => !cards.containsKey(id))) {
        final sources = await api.debts();
        if (!mounted || seq != generation) return;
        cards = {
          for (final card in sources)
            if (card.card) card.id: card.name,
        };
      }
      if (!mounted || seq != generation) return;
      setState(() {
        batch = b;
        catalog = c;
        page = p;
      });
      if (b.processing && !b.stalled) {
        timer = Timer(const Duration(seconds: 2), () => load(poll: true));
      }
    } on ApiError catch (e) {
      if (mounted && seq == generation) setState(() => error = e.message);
    } finally {
      if (mounted && seq == generation) setState(() => loading = false);
    }
  }

  Future<void> openRow(ImportRow row) async {
    timer?.cancel();
    final result = await pushImport<ReviewResult>(
      context,
      RowScreen(
        widget.api,
        widget.calendar,
        batch!,
        row,
        catalog!,
        cards: cards,
      ),
    );
    if (mounted) {
      selected.clear();
      await load(result: result);
    }
  }

  Future<void> command(ImportCommand action) async {
    timer?.cancel();
    final b = batch!;
    final cancel = action == ImportCommand.cancel,
        retry = action == ImportCommand.retry;
    final numbers = selected.toList()..sort();
    final rebase = !cancel && b.rebases.isNotEmpty;
    if (rebase) {
      final details = [
        for (final r in b.rebases)
          '${accountName(catalog!, r['account_id'])} · версия ${r['revision']}\n${displayDate(r['old_date'])} · ${rub(r['old_opening'])}\n→ ${displayDate(r['new_date'])} · ${rub(r['new_opening'])}',
      ].join('\n\n');
      final accepted = await confirm(
        context,
        'Перенести начало учёта?',
        '$details\n\nПроверьте полноту ранних операций по выписке. Перенос нужен для сохранения остатка на прежнюю дату.',
        'Согласиться с переносом',
      );
      if (!accepted || !mounted) return;
    }
    final n = retry ? numbers.length : b.count('ready');
    final detail = cancel
        ? 'Необработанные строки будут пропущены. Уже созданные операции и связи сохранятся.'
        : n == 0
        ? 'Все строки уже учтены или пропущены. Новых операций не будет.'
        : [
            if (retry)
              'Повтор строк №${numbers.join(', ')}'
            else
              'Будут обработаны все готовые строки · $n. Включены и другие страницы, независимо от фильтра.',
            if (b.count('needs_review') > 0)
              'Останутся на проверке · ${b.count('needs_review')}',
            if (rebase) 'Перенос начала учёта согласован.',
            'Будут применены выбранные операции и связи. Проверьте результат после обработки.',
          ].join('\n\n');
    final label = cancel
        ? 'Отменить импорт'
        : retry
        ? 'Повторить обработку'
        : n == 0
        ? 'Завершить импорт'
        : 'Подтвердить импорт';
    var impact = cancel || n == 0 ? null : b.preview;
    var changed = impact != null && b.previewChanged;
    while (mounted) {
      final token = changed ? impact?.token : null;
      if (changed && token == null) {
        setState(() => error = 'Обновите расчёт выписки перед подтверждением.');
        return;
      }
      ImportImpact? replacement;
      final result = await review(
        context,
        changed ? 'Расчёт импорта изменился' : '$label?',
        [
          if (changed) 'Проверьте новые суммы перед подтверждением.',
          if (impact != null) importSummary(impact, catalog!),
          detail,
        ].join('\n\n'),
        cancel
            ? 'Остановить'
            : n == 0
            ? 'Завершить'
            : changed
            ? 'Подтвердить новый расчёт'
            : 'Подтвердить',
        (key, _) async {
          await widget.api.commandImport(
            b,
            action,
            key,
            numbers: retry ? numbers : null,
            confirmRebase: rebase,
            previewToken: token,
          );
        },
        handleConflict: (e) {
          if (cancel || e.status != 409 || e.code != 'IMPORT_PREVIEW_CHANGED') {
            return false;
          }
          replacement = ImportImpact.replacement(e.details);
          return replacement != null;
        },
        destructive: cancel,
      );
      if (!mounted) return;
      if (replacement == null) {
        await load(reset: result != ReviewResult.cancelled, result: result);
        return;
      }
      impact = replacement;
      changed = true;
    }
  }

  Future<void> bulk(String action) async {
    final b = batch!;
    final nums = selected.toList()..sort();
    final skip = action == 'SKIP';
    final result = await review(
      context,
      skip ? 'Пропустить строки?' : 'Отложить строки?',
      '№${nums.join(', ')}\n${skip ? 'Их уже нельзя будет провести в этом импорте.' : 'Строки останутся на проверке. Для них понадобится новое решение.'}',
      skip ? 'Пропустить' : 'Отложить',
      (key, _) async {
        await widget.api.decideImport(b, [
          for (final n in nums) {'number': n, 'action': action},
        ], key);
      },
      destructive: skip,
    );
    if (mounted && result != ReviewResult.cancelled) {
      await load(reset: true, result: result);
    }
  }

  void changePage(String? next) {
    if (next == null) {
      cursors.removeLast();
    } else {
      cursors.add(next);
    }
    if (filter != 'FAILED') selected.clear();
    if (scroll.hasClients) scroll.jumpTo(0);
    load();
  }

  void select(ImportRow row, bool on) {
    final group = {row.number, ?row.pair};
    if (on && selected.union(group).length > 100) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('За один раз можно выбрать до 100 строк.'),
        ),
      );
      return;
    }
    setState(() {
      if (on) {
        selected.addAll(group);
      } else {
        selected.removeAll(group);
      }
    });
  }

  Widget header(ImportBatch b) {
    final total = b.count('total');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (b.status == 'PREVIEW') ...[
          const Text('Шаг 3 из 3 · Проверка', style: hint),
          smallGap,
        ],
        Panel(
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 4,
              runSpacing: 4,
              children: [
                Text('${b.format} · Строк $total', style: hint),
                BatchLabel(b),
              ],
            ),
            smallGap,
            Text(b.name, style: section),
            smallGap,
            Text(
              '${localDay(widget.calendar.dayAt(b.created))} · Ваш импорт',
              style: hint,
            ),
            if (b.templateId != null)
              Text(
                'Личный шаблон · v${b.parameters['template_revision']}',
                style: hint,
              ),
            if (b.processing) ...[
              gap,
              if (!b.stalled) ...[
                LinearProgressIndicator(
                  value: total > 0 ? 1 - b.count('queued') / total : null,
                ),
                smallGap,
              ],
              Metric('В очереди', '${b.count('queued')}'),
              if (b.stalled) ...[
                smallGap,
                Notice(deliveryMessage(b)),
                smallGap,
                const Text(
                  'Не загружайте выписку повторно. Проведённые операции сохранены. После восстановления сервиса проверьте статус.',
                  style: hint,
                ),
                smallGap,
                OutlinedButton.icon(
                  onPressed: loading ? null : () => load(),
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(loading ? 'Проверяем…' : 'Проверить статус'),
                ),
              ] else
                Text(deliveryMessage(b), style: hint),
            ],
            if (b.status != 'PREVIEW') ...[
              gap,
              Metric('Создано', '${b.count('created')}'),
              Metric('Связано', '${b.count('linked')}'),
              Metric('Пропущено', '${b.count('skipped')}'),
              Metric('С ошибкой', '${b.count('failed')}'),
              Metric('Требуют проверки', '${b.count('needs_review')}'),
            ],
            if (b.editable) ...[
              smallGap,
              Metric('Готовы к записи', '${b.count('ready')}', color: pine),
              if (b.status == 'PREVIEW')
                Metric(
                  'На проверке',
                  '${b.count('needs_review')}',
                  color: b.count('needs_review') > 0 ? amberInk : pine,
                ),
              if (b.status == 'PREVIEW' && b.count('skipped') > 0)
                Metric('Пропущено', '${b.count('skipped')}'),
              const Text(
                'Нажмите на строку для проверки. Отметьте несколько строк, чтобы отложить или пропустить их.',
                style: hint,
              ),
            ],
            if (b.rebases.isNotEmpty && b.editable) ...[
              gap,
              const Notice(
                'Ранние операции требуют переноса начала учёта. Даты и суммы нужно подтвердить отдельно.',
                error: false,
              ),
            ],
          ],
        ),
        if (b.previewChanged) ...[
          gap,
          const Notice(
            'Расчёт изменился после предпросмотра. Проверьте обновлённые суммы.',
          ),
        ],
        if (b.preview case final preview?
            when preview.accounts.isNotEmpty || preview.negative) ...[
          gap,
          ImportBalances(preview, catalog!),
        ],
        if (b.actual case final actual?
            when actual.accounts.isNotEmpty || actual.negative) ...[
          gap,
          ImportBalances(actual, catalog!, actual: true),
        ],
        if (b.differences.contains('BALANCES_CHANGED')) ...[
          gap,
          const Notice('Итоговые остатки отличаются от предпросмотра.'),
        ],
        if (notice != null) ...[gap, Notice(notice!)],
        if (error != null) ...[gap, Notice(error!, retry: () => load())],
        gap,
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final status in <String?>[
              null,
              ...rowLabels.keys.where((s) => b.count(s) > 0),
            ])
              ChoiceChip(
                label: Text(
                  status == null
                      ? 'Все · $total'
                      : '${rowLabels[status]} · ${b.count(status)}',
                ),
                selected: status == filter,
                onSelected: loading
                    ? null
                    : (_) {
                        filter = status;
                        load(reset: true);
                      },
              ),
          ],
        ),
        smallGap,
        if (loading && !b.processing) const LinearProgressIndicator(),
        if (b.editable && filter == 'FAILED')
          const Text(
            'Выберите строки для повторной обработки. Парные переводы повторяются вместе.',
            style: hint,
          ),
        smallGap,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final b = batch, p = page;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          b?.stalled == true
              ? 'Импорт остановлен'
              : b?.processing == true
              ? 'Обработка'
              : b?.editable == false
              ? 'Результат импорта'
              : 'Предпросмотр',
        ),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            onPressed: loading ? null : () => load(),
            icon: const Icon(Icons.refresh),
          ),
          if (b != null && (b.editable || b.processing))
            IconButton(
              tooltip: 'Отменить импорт',
              onPressed: loading ? null : () => command(ImportCommand.cancel),
              icon: const Icon(Icons.stop_circle_outlined),
            ),
        ],
      ),
      body: b == null || p == null
          ? error == null
                ? const Center(child: CircularProgressIndicator())
                : Body(children: [Notice(error!, retry: () => load())])
          : SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: Column(
                    children: [
                      Expanded(
                        child: ListView.builder(
                          controller: scroll,
                          padding: const EdgeInsets.fromLTRB(18, 10, 18, 16),
                          itemCount: p.items.length + 2,
                          itemBuilder: (_, index) {
                            if (index == 0) return header(b);
                            if (index == p.items.length + 1) {
                              return Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  if (cursors.length > 1)
                                    TextButton(
                                      onPressed: loading
                                          ? null
                                          : () => changePage(null),
                                      child: const Text('Назад'),
                                    ),
                                  if (cursors.length > 1 || p.next != null)
                                    Text('Стр. ${cursors.length}', style: hint),
                                  if (p.next != null)
                                    TextButton(
                                      onPressed: loading
                                          ? null
                                          : () => changePage(p.next),
                                      child: const Text('Далее'),
                                    ),
                                ],
                              );
                            }
                            final r = p.items[index - 1];
                            return AbsorbPointer(
                              absorbing: loading || error != null,
                              child: Row(
                                children: [
                                  if (b.editable &&
                                      r.editable &&
                                      (!r.decision.containsKey('pair_number') ||
                                          filter == 'FAILED'))
                                    Checkbox(
                                      semanticLabel:
                                          'Выбрать строку №${r.number}',
                                      value: selected.contains(r.number),
                                      onChanged: (v) => select(r, v!),
                                    ),
                                  Expanded(
                                    child: RowCard(
                                      r,
                                      catalog!,
                                      () => openRow(r),
                                      cards: cards,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                      if (b.editable &&
                          error == null &&
                          (selected.isNotEmpty || b.canApprove))
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 6, 18, 12),
                          child: selected.isEmpty
                              ? Primary(
                                  b.count('ready') == 0
                                      ? 'Завершить импорт'
                                      : 'Подтвердить готовые · ${b.count('ready')}',
                                  loading
                                      ? null
                                      : () => command(ImportCommand.approve),
                                )
                              : Wrap(
                                  alignment: WrapAlignment.center,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text('Выбрано · ${selected.length}'),
                                    IconButton(
                                      tooltip: 'Снять выбор',
                                      onPressed: () => setState(selected.clear),
                                      icon: const Icon(Icons.close),
                                    ),
                                    if (filter == 'FAILED')
                                      FilledButton(
                                        onPressed: loading
                                            ? null
                                            : () =>
                                                  command(ImportCommand.retry),
                                        child: const Text('Повторить'),
                                      )
                                    else ...[
                                      TextButton(
                                        onPressed: loading
                                            ? null
                                            : () => bulk('NEEDS_FIX'),
                                        child: const Text('Отложить'),
                                      ),
                                      TextButton(
                                        onPressed: loading
                                            ? null
                                            : () => bulk('SKIP'),
                                        child: const Text('Пропустить'),
                                      ),
                                    ],
                                  ],
                                ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}
