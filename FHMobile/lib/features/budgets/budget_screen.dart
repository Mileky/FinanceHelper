import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/budget_models.dart';
import '../../core/network/errors.dart';
import '../../core/ui/command.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/paged_list.dart';
import '../../core/ui/style.dart';
import 'budget_editor.dart';
import 'budget_plans.dart';
import 'budget_widgets.dart';

class BudgetGlance extends StatefulWidget {
  const BudgetGlance(this.api, this.calendar, this.open, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  final ValueChanged<Widget> open;
  @override
  State<BudgetGlance> createState() => _BudgetGlanceState();
}

class _BudgetGlanceState extends State<BudgetGlance> {
  late final data = widget.api.budget(monthKey(widget.calendar.today));
  void open() => widget.open(
    BudgetScreen(widget.api, widget.calendar.today, calendar: widget.calendar),
  );

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.white,
    borderRadius: BorderRadius.circular(20),
    child: InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: open,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Row(
              children: [
                Icon(Icons.pie_chart_outline_rounded, color: pine),
                SizedBox(width: 10),
                Expanded(child: Text('Бюджет на месяц', style: section)),
                Icon(Icons.chevron_right_rounded, color: muted),
              ],
            ),
            const SizedBox(height: 10),
            FutureBuilder(
              future: data,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return const Text(
                    'Лимиты недоступны. Откройте бюджет, чтобы повторить запрос.',
                  );
                }
                if (!snapshot.hasData) return const LinearProgressIndicator();
                final summary = snapshot.requireData;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (summary.approved != null)
                      ProgressBlock(summary.total, compact: true)
                    else if (summary.draft == null)
                      const Text(
                        'Задать общий лимит и лимиты категорий',
                        style: TextStyle(color: pine),
                      ),
                    if (summary.draft != null)
                      Text(
                        'Черновик · ${rub(summary.draft!.total)}',
                        style: const TextStyle(color: muted),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    ),
  );
}

class BudgetScreen extends StatefulWidget {
  const BudgetScreen(
    this.api,
    this.today, {
    this.initialMonth,
    this.calendar,
    super.key,
  });
  final BusinessCalendar? calendar;
  final DateTime? initialMonth;
  final FinanceApi api;
  final DateTime today;
  @override
  State<BudgetScreen> createState() => _BudgetScreenState();
}

class _BudgetScreenState extends State<BudgetScreen> {
  late DateTime month =
      widget.initialMonth ?? DateTime(widget.today.year, widget.today.month);
  late Future<BudgetSummary> data = widget.api.budget(monthKey(month));
  String? conflict;
  final receipts = <String, BudgetVersion>{};

  void refresh({int shift = 0, String? warning}) {
    setState(() {
      month = DateTime(month.year, month.month + shift);
      conflict = warning;
      data = widget.api.budget(monthKey(month));
    });
  }

  Future<void> edit(BudgetSummary base) async {
    final result = await Navigator.push<ReviewResult>(
      context,
      MaterialPageRoute(builder: (_) => BudgetEditor(widget.api, base)),
    );
    if (!mounted) return;
    if (result == ReviewResult.saved) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Черновик сохранён')));
    }
    refresh(
      warning: result == ReviewResult.checkHistory
          ? 'Проверьте версию перед повторным сохранением.'
          : null,
    );
  }

  Future<void> approve(BudgetSummary base) async {
    final draft = base.draft!;
    late BudgetVersion receipt;
    final result = await review(
      context,
      'Утвердить бюджет?',
      '${monthName(base.month)}\n${versionSummary(draft)}\n\n'
          'Эти лимиты станут действующими. Для затронутых планов появятся новые варианты. Утвердить их можно отдельно. Операции по счетам не изменятся.',
      'Утвердить',
      (key, _) async {
        receipt = await widget.api.confirmBudget(base.month, draft, key);
      },
    );
    if (!mounted || result == ReviewResult.cancelled) return;
    if (result == ReviewResult.saved) {
      receipts[base.month] = receipt;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Бюджет утверждён')));
    }
    refresh(
      warning: switch (result) {
        ReviewResult.conflict => 'Черновик изменился или категория недоступна. Сверьте текущие лимиты и при необходимости отредактируйте черновик.',
        ReviewResult.checkHistory =>
          'Проверьте состояние бюджета перед повторным утверждением.',
        _ => null,
      },
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Бюджет'),
      actions: [
        IconButton(
          tooltip: 'Текущий месяц',
          onPressed: () {
            month = widget.today;
            refresh();
          },
          icon: const Icon(Icons.today_outlined),
        ),
        IconButton(
          tooltip: 'Обновить',
          onPressed: () => refresh(),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: Body(
      children: [
        Row(
          children: [
            IconButton(
              tooltip: 'Предыдущий месяц',
              onPressed: month.year == 1 && month.month == 1
                  ? null
                  : () => refresh(shift: -1),
              icon: const Icon(Icons.chevron_left_rounded),
            ),
            Expanded(
              child: Text(
                monthName(monthKey(month)),
                style: section,
                textAlign: TextAlign.center,
              ),
            ),
            IconButton(
              tooltip: 'Следующий месяц',
              onPressed: month.year == 9999 && month.month == 12
                  ? null
                  : () => refresh(shift: 1),
              icon: const Icon(Icons.chevron_right_rounded),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (conflict != null) ...[
          Notice(conflict!),
          const SizedBox(height: 12),
        ],
        if (receipts[monthKey(month)] case final receipt?
            when receipt.recalculations.isNotEmpty) ...[
          BudgetPlans(
            widget.api,
            widget.calendar ?? BusinessCalendar('UTC'),
            receipt,
            key: ObjectKey(receipt),
          ),
          const SizedBox(height: 16),
        ],
        FutureBuilder(
          future: data,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const LinearProgressIndicator();
            }
            if (snapshot.hasError) {
              return Notice(
                (snapshot.error as ApiError).message,
                retry: () => refresh(),
              );
            }
            final summary = snapshot.requireData;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Panel(
                  children: [
                    Label(
                      summary.approved == null
                          ? 'Расходы за месяц'
                          : 'Действующий бюджет · версия ${summary.approved!.revision}',
                    ),
                    ProgressBlock(summary.total),
                    const SizedBox(height: 12),
                    const Text(
                      'Расходы за вычетом возвратов. Переводы и погашение основного долга не учитываются.',
                      style: TextStyle(color: muted, fontSize: 13),
                    ),
                    if (summary.approved?.exceedsTotal == true) ...[
                      const SizedBox(height: 14),
                      const Notice(excessMessage),
                    ],
                  ],
                ),
                const SizedBox(height: 16),
                if (summary.draft case final draft?) ...[
                  Panel(
                    color: const Color(0xffe6f4ec),
                    children: [
                      Label('Черновик · версия ${draft.revision}'),
                      VersionDetails(draft),
                      const SizedBox(height: 10),
                      const Text(
                        'Пока вы не утвердите черновик, лимиты не изменятся.',
                        style: TextStyle(color: muted),
                      ),
                      const SizedBox(height: 16),
                      Primary('Утвердить черновик', () => approve(summary)),
                      TextButton(
                        onPressed: () => edit(summary),
                        child: const Text('Изменить черновик'),
                      ),
                    ],
                  ),
                ] else
                  Primary(
                    summary.approved == null
                        ? 'Создать бюджет'
                        : 'Изменить лимиты',
                    () => edit(summary),
                    icon: summary.approved == null
                        ? Icons.add
                        : Icons.edit_outlined,
                  ),
                if (summary.categories.isNotEmpty) ...[
                  const SizedBox(height: 26),
                  const Text('Лимиты категорий', style: section),
                  const SizedBox(height: 6),
                  const Text(
                    'В расход категории уже входят её подкатегории.',
                    style: TextStyle(color: muted),
                  ),
                  for (final (category, progress) in summary.categories) ...[
                    const SizedBox(height: 12),
                    Panel(
                      children: [
                        Label(
                          '${category.name}${category.userId == null ? '' : ' · Подкатегория'}',
                        ),
                        ProgressBlock(progress, compact: true),
                      ],
                    ),
                  ],
                ],
                if (summary.revision > 0) ...[
                  const SizedBox(height: 20),
                  ExpansionTile(
                    key: ObjectKey(summary),
                    tilePadding: EdgeInsets.zero,
                    title: const Text('История версий', style: section),
                    children: [
                      PagedList<BudgetVersion>(
                        fetch: (cursor) =>
                            widget.api.budgetVersions(summary.month, cursor),
                        item: (v) => Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Panel(
                            children: [
                              Label(
                                '${v.approved ? 'Утверждён' : 'Черновик'} · №${v.revision} · ${localDay(v.created)}',
                              ),
                              VersionDetails(v),
                            ],
                          ),
                        ),
                        empty: const Text('Нет сохранённых версий'),
                      ),
                    ],
                  ),
                ],
              ],
            );
          },
        ),
      ],
    ),
  );
}
