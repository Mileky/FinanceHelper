import '../budgets/budget_screen.dart';
import '../planning/plan_editor.dart';
import '../planning/plan_reports.dart';
import '../planning/plan_screen.dart';
import 'advice_amounts.dart';
import 'insight_ui.dart';
import 'payment_preview.dart';

class AdviceView extends StatefulWidget {
  const AdviceView(this.api, this.calendar, this.show, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  final ValueChanged<int> show;
  @override
  State<AdviceView> createState() => _AdviceViewState();
}

class _AdviceViewState extends State<AdviceView> {
  int filter = 0;
  bool busy = false;
  String? notice;
  late var data = load();
  Future<(List<Advice>, Map<String, String>)> load() async {
    final list = await widget.api.advice();
    final labels = <String, String>{};
    try {
      if (list.any((a) => a.kind == 'CATEGORY')) {
        for (final c in await widget.api.categories(archived: true)) {
          labels[c.id] = c.name;
        }
      }
      if (list.any((a) => a.kind == 'GOAL')) {
        for (final g in await widget.api.goals()) {
          labels[g.id] = g.name;
        }
      }
    } on ApiError catch (_) {}
    list.sort(
      (a, b) => a.open != b.open
          ? (a.open ? -1 : 1)
          : a.open
          ? a.month.compareTo(b.month)
          : b.created.compareTo(a.created),
    );
    return (list, labels);
  }

  void refresh([String? text]) => setState(() {
    notice = text;
    data = load();
  });
  Future<void> start() async {
    if (busy) return;
    setState(() {
      busy = true;
      notice = null;
    });
    Outlook? run;
    try {
      run = await widget.api.outlook();
    } on ApiError catch (_) {}
    if (!mounted) return;
    setState(() => busy = false);
    final input =
        run?.proposal() ??
        {
          'name': 'Расчёт по плану',
          'options': {'horizon': 3},
        };
    final text = run?.available == true
        ? 'Учтём прогноз на текущий и следующий месяц, лимиты и платежи. Третий месяц рассчитает планировщик.'
        : 'Полного прогноза пока нет. Используем доступные факты, календарь и правила планировщика.';
    final result = await review(
      context,
      'Рассчитать рекомендации?',
      '$text\n\nСохраним предложение плана на три месяца. Оно не изменит действующий план, счета или бюджет.',
      'Рассчитать',
      (key, _) async {
        if (run != null && (await widget.api.outlook()).basis != run!.basis) {
          throw const ApiError('FINANCE_CONFLICT', status: 409);
        }
        await widget.api.savePlan(PlanSave.proposal, input, key);
      },
    );
    if (!mounted) return;
    if (result != ReviewResult.cancelled) {
      filter = 0;
      refresh(switch (result) {
        ReviewResult.saved => 'Расчёт сохранён в разделе «Цели и план». Советы появляются, когда есть подходящее условие.',
        ReviewResult.conflict =>
          'Данные изменились. Проверьте прогноз и пересчитайте.',
        _ => 'Проверьте список предложений перед повтором.',
      });
    }
  }

  Future<void> edit() async {
    await openPage<PlanVersion>(
      context,
      PlanEditor(widget.api, widget.calendar),
    );
    if (mounted) refresh();
  }

  Future<void> details(Advice item, String? label) async {
    final changed = await openPage<bool>(
      context,
      _AdviceDetails(widget.api, widget.calendar, item, label),
    );
    if (mounted) {
      if (changed == true) filter = 1;
      refresh();
    }
  }

  @override
  Widget build(BuildContext context) => LoadedBody(data, refresh, (d) {
    final (items, names) = d;
    final list = items
        .where(
          (a) => switch (filter) {
            0 => a.open,
            1 => a.status == 'ACCEPTED',
            _ => !a.open && a.status != 'ACCEPTED',
          },
        )
        .toList();
    return Body(
      children: [
        Panel(
          color: mist,
          children: [
            const Text('Варианты для вашего плана', style: section),
            smallGap,
            const Text(
              'Проверим бюджет, обязательства, подушку и цели. Изменения потребуют отдельного утверждения.',
              style: hint,
            ),
            gap,
            Primary(
              'Рассчитать рекомендации',
              busy ? null : start,
              busy: busy,
              icon: Icons.auto_graph_rounded,
            ),
            TextButton(
              onPressed: busy ? null : edit,
              child: const Text('Задать свои суммы'),
            ),
          ],
        ),
        gap,
        if (notice != null) ...[Notice(notice!, error: false), gap],
        Wrap(
          spacing: 6,
          children: [
            for (final (i, label) in ['Новые', 'Принятые', 'Архив'].indexed)
              ChoiceChip(
                label: Text(label),
                selected: i == filter,
                showCheckmark: false,
                onSelected: (_) => setState(() => filter = i),
              ),
          ],
        ),
        gap,
        if (list.isEmpty)
          Panel(
            children: [
              Text(
                [
                  'Пока нет новых рекомендаций',
                  'Пока нет принятых предложений',
                  'Здесь будут отклонённые и устаревшие советы',
                ][filter],
                style: section,
              ),
              if (filter == 0) ...[
                smallGap,
                const Text(
                  'Создайте предложение плана или пересчитайте его после изменения данных.',
                  style: hint,
                ),
              ],
            ],
          ),
        for (final a in list) ...[
          Panel(
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  StateLabel(
                    adviceStatus(a),
                    a.open || a.status == 'ACCEPTED' ? pine : muted,
                  ),
                  Text(monthName(a.month), style: hint),
                ],
              ),
              gap,
              Text(adviceName(a), style: section),
              smallGap,
              if (names[a.subject] != null)
                Text(names[a.subject]!, style: hint),
              Text(
                reasons[a.reason] ?? 'Проверьте условия расчёта.',
                style: hint,
              ),
              gap,
              AdviceAmounts(a, compact: true),
              TextButton.icon(
                onPressed: () => details(a, names[a.subject]),
                icon: const Icon(Icons.arrow_forward_rounded, size: 19),
                label: Text(a.actionable ? 'Посмотреть эффект' : 'Подробнее'),
              ),
            ],
          ),
          gap,
        ],
      ],
    );
  });
}

class _AdviceDetails extends StatefulWidget {
  const _AdviceDetails(this.api, this.calendar, this.a, this.subject);
  final FinanceApi api;
  final BusinessCalendar calendar;
  final Advice a;
  final String? subject;
  @override
  State<_AdviceDetails> createState() => _AdviceDetailsState();
}

class _AdviceDetailsState extends State<_AdviceDetails> {
  bool busy = false;
  String? error;
  Advice get item => widget.a;

  Future<void> adjustPayment() async {
    final saved = await openPage<PlanVersion>(
      context,
      PaymentPreview(widget.api, widget.calendar, item),
    );
    if (mounted && saved != null) Navigator.pop(context, false);
  }

  Future<void> visit({
    bool edit = false,
    bool compare = false,
    bool proposal = false,
    String? versionId,
  }) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final base = await widget.api.version(
        proposal || compare ? item.proposalId! : versionId ?? item.sourceId,
      );
      if (!mounted) return;
      if (edit) {
        await openPage<PlanVersion>(
          context,
          PlanEditor(widget.api, widget.calendar, source: base),
        );
      } else {
        await openPage<void>(
          context,
          compare
              ? PlanReport.fromSource(
                  widget.api,
                  base,
                  base.parameters['parent_id'] as String? ?? item.sourceId,
                )
              : PlanScreen(widget.api, widget.calendar, base),
        );
      }
      if (mounted) Navigator.pop(context, false);
    } on ApiError catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = e.message;
        });
      }
    }
  }

  Future<void> budget() async {
    await openPage<void>(
      context,
      BudgetScreen(
        widget.api,
        widget.calendar.today,
        calendar: widget.calendar,
        initialMonth: DateTime.parse('${item.month}-01'),
      ),
    );
    if (mounted) Navigator.pop(context, false);
  }

  Future<void> decide(bool accept) async {
    if (busy || !item.open || accept && !item.actionable) return;
    PlanVersion? next;
    final result = await review(
      context,
      accept ? 'Принять рекомендацию?' : 'Отклонить рекомендацию?',
      [
        '${adviceName(item)} · ${monthName(item.month)}',
        adviceFigures(item),
        if (accept && item.extraPayment) paymentEffect(item),
        accept
            ? "Откроется предложение плана для проверки. Утверждение выполняется отдельно. Деньги не спишутся."
            : "Решение останется в архиве. Счета и план не изменятся.",
      ].join('\n\n'),
      accept ? 'Создать предложение' : 'Отклонить',
      (key, _) async {
        if (accept) {
          next = await widget.api.acceptAdvice(item, key);
        } else {
          await widget.api.dismissAdvice(item, key);
        }
      },
    );
    if (!mounted || result == ReviewResult.cancelled) return;
    if (result != ReviewResult.saved) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result == ReviewResult.conflict
                ? 'Условия изменились. Список обновлён.'
                : 'Проверьте историю решений.',
          ),
        ),
      );
    }
    if (next != null) {
      setState(() => busy = true);
      await openPage<void>(
        context,
        PlanScreen(widget.api, widget.calendar, next!),
      );
    }
    if (mounted) Navigator.pop(context, next != null);
  }

  @override
  Widget build(BuildContext context) {
    final a = item;
    return Scaffold(
      appBar: AppBar(title: const Text('Рекомендация')),
      body: Body(
        children: [
          Wrap(
            spacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              StateLabel(adviceStatus(a), pine),
              Text(monthName(a.month), style: hint),
            ],
          ),
          gap,
          Text(adviceName(a), style: title.copyWith(fontSize: 25)),
          gap,
          Panel(
            children: [
              const Label('Почему это важно'),
              Text(
                reasons[a.reason] ?? 'Условия финансового плана изменились.',
              ),
              if (widget.subject != null) ...[
                smallGap,
                Text(widget.subject!, style: section),
              ],
              gap,
              AdviceAmounts(a),
              gap,
              Text(
                'Источник · предложение плана от ${whenBuilt(a.created, widget.calendar)}',
                style: hint,
              ),
              if (a.sourceId != a.planId)
                TextButton(
                  onPressed: busy ? null : () => visit(),
                  child: const Text('Текущая основа совета'),
                ),
              if (a.basisId != null && a.basisId != a.sourceId)
                TextButton(
                  onPressed: busy ? null : () => visit(versionId: a.basisId),
                  child: const Text('План для сравнения расходов'),
                ),
              TextButton(
                onPressed: busy ? null : () => visit(versionId: a.planId),
                child: const Text('Исходный план'),
              ),
            ],
          ),
          gap,
          if (a.open && (a.kind == 'BUDGET' || a.kind == 'CATEGORY')) ...[
            TextButton.icon(
              onPressed: busy ? null : budget,
              icon: const Icon(Icons.pie_chart_outline),
              label: const Text('Проверить бюджет месяца'),
            ),
            gap,
          ],
          if (a.action == 'REDUCE_OPTIONAL') ...[
            const Notice(
              'Расчёт предлагает сократить будущие необязательные траты на 20%. Это стартовый вариант. В своём сценарии можно задать другую сумму.',
              error: false,
            ),
            gap,
          ],
          if (error != null) ...[Notice(error!), gap],
          if (a.open) ...[
            if (a.actionable) ...[
              if (a.extraPayment) ...[
                OutlinedButton(
                  onPressed: busy ? null : adjustPayment,
                  child: const Text('Оставить запас'),
                ),
                smallGap,
              ],
              Primary(
                a.noSpareCash
                    ? 'Продолжить без запаса'
                    : 'Принять рекомендацию',
                busy ? null : () => decide(true),
              ),
              TextButton(
                onPressed: busy ? null : () => visit(edit: true),
                child: const Text('Изменить сценарий'),
              ),
            ] else ...[
              const Notice(
                'Можно отклонить предупреждение. План и платежи останутся прежними.',
                error: false,
              ),
              gap,
            ],
            OutlinedButton(
              onPressed: busy ? null : () => decide(false),
              child: const Text('Отклонить'),
            ),
          ],
          if (a.proposalId != null) ...[
            Primary(
              'Открыть предложение',
              busy ? null : () => visit(proposal: true),
            ),
            TextButton(
              onPressed: busy ? null : () => visit(compare: true),
              child: const Text('Сравнить планы'),
            ),
          ],
          if (a.status == 'STALE')
            const Notice(
              'Условия изменились. Для нового решения пересчитайте рекомендации.',
              error: false,
            ),
          if (busy) const LinearProgressIndicator(),
        ],
      ),
    );
  }
}
