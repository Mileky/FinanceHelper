import 'package:material_ui/material_ui.dart';

import '../../core/network/errors.dart';
import 'assumptions.dart';
import 'plan_breakdown.dart';
import 'plan_editor.dart';
import 'plan_messages.dart';
import 'plan_reports.dart';
import 'planning_ui.dart';

class PlanScreen extends StatefulWidget {
  const PlanScreen(
    this.api,
    this.calendar,
    this.initial, {
    this.previewInput,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final PlanVersion initial;
  final Json? previewInput;
  @override
  State<PlanScreen> createState() => _PlanScreenState();
}

class _PlanScreenState extends State<PlanScreen> {
  late PlanVersion plan = widget.initial;
  late var data = load();
  String? notice;
  bool pastProposal = false;
  final scroll = ScrollController();
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  Future<Map<String, String>> load() async {
    if (plan.id != null) {
      plan = await widget.api.version(
        plan.id!,
        scenario: plan.status == 'SCENARIO',
      );
    }
    pastProposal = false;
    if (plan.stale && plan.status == 'PROPOSED') {
      try {
        final current = await widget.api.approvedPlan();
        pastProposal = current != null && current.revision >= plan.revision;
      } on ApiError catch (_) {}
    }
    final names = <String, String>{};
    if (rows(
      plan.input,
      'months',
    ).any((m) => rows(m, 'categories').isNotEmpty)) {
      for (final c in await widget.api.categories(archived: true)) {
        names[c.id] = c.name;
      }
    }
    if (plan.months.any((m) => rows(m, 'debt_payments').isNotEmpty)) {
      try {
        for (final d in await widget.api.debts()) {
          names[d.id] = d.name;
        }
      } on ApiError catch (_) {}
    }
    return names;
  }

  void refresh({PlanVersion? saved, String? message}) {
    if (scroll.hasClients) scroll.jumpTo(0);
    setState(() {
      notice = message;
      if (saved != null) plan = saved;
      data = load();
    });
  }

  Future<void> edit() async {
    if (plan.id == null) {
      Navigator.pop(context);
      return;
    }
    final saved = await openPage<PlanVersion>(
      context,
      PlanEditor(widget.api, widget.calendar, source: plan),
    );
    if (mounted) refresh(saved: saved);
  }

  Future<void> tryGoal(Json goal, Json alternative) async {
    final adjusted = withAlternative(
      plan.options,
      goal['goal_id'],
      alternative,
    );
    final saved = await openPage<PlanVersion>(
      context,
      PlanEditor(
        widget.api,
        widget.calendar,
        source: plan,
        adjustedOptions: adjusted,
      ),
    );
    if (!mounted || saved == null) return;
    if (plan.id == null) {
      Navigator.pop(context, saved);
    } else {
      refresh(saved: saved);
    }
  }

  String get impact => [
    if (plan.peakDeficitMonth case final Json peak)
      'Пик дефицита · ${monthName(peak["month"])} · ${rub(plan.deficit)}'
    else if (plan.deficit != '0.00')
      'Пик дефицита · ${rub(plan.deficit)}',
    'Остаток к концу периода · ${rub(plan.closing)}',
  ].join('\n');
  Future<void> save(PlanSave kind) async {
    final action = switch (kind) {
      PlanSave.draft => 'Сохранить черновик',
      PlanSave.proposal => 'Создать предложение',
      PlanSave.scenario => 'Сохранить сценарий',
    };
    late PlanVersion saved;
    final result = await review(
      context,
      '$action?',
      '${plan.name}\n$impact\nРасчёт будет сохранён по актуальным данным. Действующий план и деньги на счетах останутся без изменений.',
      'Сохранить',
      (key, _) async {
        saved = await widget.api.savePlan(
          kind,
          widget.previewInput ?? plan.parameters,
          key,
        );
      },
    );
    if (!mounted) return;
    if (result == ReviewResult.saved) {
      Navigator.pop(context, saved);
    } else if (reviewNotice(result) != null) {
      refresh(message: reviewNotice(result));
    }
  }

  Future<void> cancelProposal() async {
    final proposal = plan;
    late PlanVersion cancelled;
    final result = await review(
      context,
      'Отменить предложение V${proposal.revision}?',
      '${proposal.name}\nПредложение останется в истории. Действующий план и платежи сохранятся.',
      'Отменить предложение',
      (key, _) async {
        cancelled = await widget.api.cancelPlan(proposal, key);
      },
      destructive: true,
    );
    if (!mounted || result == ReviewResult.cancelled) return;
    if (result == ReviewResult.saved) {
      refresh(
        saved: cancelled,
        message: 'Предложение отменено. Действующий план сохранён.',
      );
    } else {
      refresh(message: reviewNotice(result));
    }
  }

  Future<void> approve() async {
    late PlanVersion saved;
    final result = await review(
      context,
      'Утвердить план V${plan.revision}?',
      '${plan.name}\n$impact\nЭта версия станет действующей. Прежняя сохранится в истории. В календаре появятся плановые взносы. Деньги останутся на счетах.',
      'Утвердить',
      (key, _) async {
        saved = await widget.api.approvePlan(plan, key);
      },
    );
    if (!mounted || result == ReviewResult.cancelled) return;
    if (result == ReviewResult.saved) {
      refresh(saved: saved, message: 'Утверждена версия V${saved.revision}.');
    } else {
      refresh(message: reviewNotice(result));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Финансовый план')),
    body: LoadedBody(data, () => refresh(), (categories) {
      final v = plan,
          preview = v.id == null,
          short = v.deficit != '0.00',
          goals = v.goals;
      final peak = v.peakDeficitMonth;
      final risk = v.months.where((m) => m['timing_gap'] != '0.00').firstOrNull;
      final options = v.options;
      final order = options['order'] == null
          ? orderLabels.keys
          : codes(options, 'order');
      return SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              controller: scroll,
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 36),
              children: [
                if (notice != null) ...[
                  Notice(
                    notice!,
                    error: !v.approved && v.status != 'CANCELLED',
                  ),
                  gap,
                ],
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  children: [
                    StateLabel(versionLabel(v), pine),
                    Text(
                      'На ${displayDate(v.input['as_of'])} · ${v.horizon} мес.',
                      style: hint,
                    ),
                  ],
                ),
                smallGap,
                Text(v.name, style: title),
                gap,
                if (pastProposal) ...[
                  const Notice(
                    'Для этой версии план уже утверждён. Предложение сохранено в истории.',
                    error: false,
                  ),
                  gap,
                ] else if (v.stale && v.status != 'CANCELLED') ...[
                  const Notice(
                    'Данные изменились. Для утверждения создайте новое предложение.',
                  ),
                  gap,
                ],
                PlanHero(
                  short ? 'Пиковый дефицит' : 'Свободно к концу плана',
                  short ? v.deficit : v.closing,
                  short
                      ? (peak == null
                            ? 'Максимальная нехватка за один месяц'
                            : monthName(peak['month']))
                      : 'На начало расчёта · ${money(v.input, 'free_cash')}',
                  alert: short,
                ),
                gap,
                if (short) ...[
                  Text(
                    (peak == null ? null : fundingGap(peak)) ?? 'Остатка и ожидаемых доходов не хватает на обязательные расходы и минимальные платежи.',
                    style: const TextStyle(color: danger),
                  ),
                  gap,
                ],
                if (risk != null) ...[
                  Notice(
                    '${monthName(risk['month'])} · до поступления денег может не хватить ${money(risk, 'timing_gap')}. Сверьте даты платежей.',
                  ),
                  gap,
                ],
                if (goals.any((g) => g['shortfall'] != '0.00')) ...[
                  const Text(
                    'Часть целей не укладывается в срок. Ниже есть варианты изменения суммы и даты.',
                    style: hint,
                  ),
                  smallGap,
                ],
                if (v.parameters['parent_id'] case final String parent
                    when !preview && parent != v.id)
                  TextButton.icon(
                    onPressed: () => openPage<void>(
                      context,
                      PlanReport.fromSource(widget.api, v, parent),
                    ),
                    icon: const Icon(Icons.compare_arrows_rounded),
                    label: const Text('Сравнить с исходным'),
                  ),
                if (v.canApprove) Primary('Утвердить план', approve),
                if (v.status == 'PROPOSED' && v.id != null && !pastProposal)
                  TextButton(
                    onPressed: cancelProposal,
                    child: const Text(
                      'Отменить предложение',
                      style: TextStyle(color: danger),
                    ),
                  ),
                if (v.approved || v.status == 'SUPERSEDED')
                  Primary(
                    'План и факт',
                    () => openPage<void>(context, PlanReport(widget.api, v)),
                  ),
                if (preview) ...[
                  Primary('Создать предложение', () => save(PlanSave.proposal)),
                  Wrap(
                    alignment: WrapAlignment.spaceEvenly,
                    children: [
                      TextButton(
                        onPressed: () => save(PlanSave.draft),
                        child: const Text('В черновики'),
                      ),
                      TextButton(
                        onPressed: v.parameters['name'] == null
                            ? null
                            : () => save(PlanSave.scenario),
                        child: const Text('Сохранить сценарий'),
                      ),
                    ],
                  ),
                  if (v.parameters['name'] == null)
                    const Text(
                      'Для сохранения сценария вернитесь к настройкам и укажите название.',
                      style: hint,
                    ),
                ],
                OutlinedButton.icon(
                  onPressed: edit,
                  icon: const Icon(Icons.tune),
                  label: Text(
                    preview
                        ? 'Изменить параметры'
                        : v.canApprove
                        ? 'Изменить распределение'
                        : 'Пересчитать вариант',
                  ),
                ),
                gap,
                if (v.input['reserve']['enabled'] == true) ...[
                  Panel(
                    children: [
                      const Text('Подушка безопасности', style: section),
                      smallGap,
                      Metric(
                        'Взнос в первый месяц',
                        money(v.months.first, 'reserve'),
                        color: pine,
                      ),
                      Metric(
                        'Останется накопить',
                        money(v.result, 'reserve_remaining'),
                      ),
                    ],
                  ),
                  gap,
                ],
                if (goals.isNotEmpty) ...[
                  const Text('Достижимость целей', style: section),
                  smallGap,
                  for (final g in goals) ...[
                    GoalProjection(v, g, tryOption: (a) => tryGoal(g, a)),
                    gap,
                  ],
                ],
                const Text('План по месяцам', style: section),
                smallGap,
                const Text(
                  'Прогнозные суммы могут измениться. В текущем месяце показано, что осталось получить и потратить.',
                  style: hint,
                ),
                gap,
                for (final (i, _) in v.months.indexed) ...[
                  MonthBreakdown(v, i, categories),
                  gap,
                ],
                Panel(
                  children: [
                    const Text('Основа расчёта', style: section),
                    smallGap,
                    Metric('Версия алгоритма', v.calculator),
                    Metric('Свободно на старте', money(v.input, 'free_cash')),
                    const Text(
                      'В стартовый остаток входят фактические поступления и расходы. Деньги, уже закреплённые за целями и подушкой, исключены.',
                      style: hint,
                    ),
                    gap,
                    const Label('После обязательных платежей'),
                    Text(
                      [
                        for (final k in order)
                          if (k != 'RESERVE' ||
                              v.input['reserve']['enabled'] == true)
                            orderLabels[k],
                      ].join(' → '),
                    ),
                    if (v.parameters['debt_scenario_id'] != null)
                      const Text(
                        'Учтена принятая стратегия погашения.',
                        style: hint,
                      ),
                    ...explain(codes(v.result, 'warnings')),
                  ],
                ),
                gap,
                if (v.canApprove)
                  Primary('Подтвердить версию V${v.revision}', approve),
                if (preview)
                  Primary(
                    'Подготовить к утверждению',
                    () => save(PlanSave.proposal),
                  ),
              ],
            ),
          ),
        ),
      );
    }),
  );
}
