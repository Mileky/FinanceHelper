import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/debt_models.dart';
import '../../core/network/errors.dart';
import '../../core/network/models.dart';
import '../planning/amount_sources.dart' show amountOrigin;
import '../../core/ui/command.dart';
import '../../core/ui/date_field.dart';
import '../../core/ui/finance_fields.dart';
import '../../core/ui/money.dart';
import '../../core/ui/paged_list.dart';
import '../../core/ui/style.dart';
import '../../core/ui/month.dart';
import '../calendar/calendar_ui.dart';
import 'debt_comparison.dart';
import 'debt_plan_screen.dart';
import 'debt_ui.dart';

part 'debt_results.dart';
part 'plan_resource.dart';

class DebtScenarios extends StatefulWidget {
  const DebtScenarios(this.api, this.calendar, this.debts, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  final List<Debt> debts;
  @override
  State<DebtScenarios> createState() => _DebtScenariosState();
}

class _DebtScenariosState extends State<DebtScenarios> {
  final form = GlobalKey<FormState>();
  final scroll = ScrollController();
  late final DateTime today = widget.calendar.today;
  late DateTime date = today;
  final months = TextEditingController(text: '12');
  final budget = TextEditingController();
  final extra = TextEditingController(text: '0');
  final monthly = TextEditingController();
  final budgets = TextEditingController();
  final protected = {
    for (final key in ['reserve', 'goals', 'uncertainty'])
      key: TextEditingController(text: '0'),
  };
  ExtraMode mode = ExtraMode.auto;
  String? parentId, forecastVersion;
  String? planId, planName, planError;
  int? planHorizon;
  int? planRevision;
  String manualMonths = '12';
  late DateTime manualDate = today;
  bool get fromPlan => planId != null;
  int get limit => planHorizon ?? 600;
  Future<void> usePlan() async {
    if (busy) return;
    if (fromPlan) {
      debounce?.cancel();
      generation++;
      pending = null;
      preview = null;
      loading = false;
    }
    setState(() {
      busy = true;
      planError = null;
    });
    try {
      final v = await widget.api.approvedPlan();
      if (!mounted) return;
      if (v == null || v.stale || v.input['as_of'] != isoDay(today)) {
        setState(
          () => planError = v == null
              ? 'Сначала утвердите финансовый план в разделе «Цели и план».'
              : 'Нужен план на сегодня. Пересчитайте и утвердите его в разделе «Цели и план».',
        );
        return;
      }
      change(() {
        if (!fromPlan) {
          manualMonths = months.text;
          manualDate = date;
        }
        planName = v.name;
        planId = v.id;
        planRevision = v.revision;
        planHorizon = v.horizon;
        date = DateTime.parse(v.input['as_of']);
        months.text = v.horizon.toString();
      });
    } on ApiError catch (e) {
      if (mounted) setState(() => planError = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void manual() => change(() {
    planId = planName = planError = null;
    planHorizon = planRevision = null;
    date = manualDate;
    months.text = manualMonths;
  });

  String message(ApiError e) => fromPlan && e.status == 409
      ? 'Проверьте актуальность плана, минимумы по долгам и нехватку денег по датам. После пересчёта утвердите план заново.'
      : e.message;

  Future<Json> simulate(Json draft) async {
    final result = await widget.api.simulateDebts(draft);
    if (draft['plan_id'] != result['plan_resource']?['plan_id']) {
      throw const ApiError('FINANCE_CONFLICT', status: 409);
    }
    return result;
  }

  bool redirect = true, busy = false, byMonth = false;
  int version = 0;
  String? error, previewError;
  Timer? debounce;
  int generation = 0;
  Json? preview;
  Future<Json>? pending;
  bool loading = false;
  late var portfolio = widget.debts;
  Iterable<Debt> get active =>
      portfolio.where((v) => !v.closed && v.principal != '0.00');
  late final ids = active.take(20).map((d) => d.id).toSet();
  bool get transfer => mode != ExtraMode.none && redirect;

  @override
  void dispose() {
    debounce?.cancel();
    scroll.dispose();
    for (final c in [
      months,
      budget,
      extra,
      monthly,
      budgets,
      ...protected.values,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  static String _lines(Object? values) =>
      (values as List? ?? const []).cast<String>().map(amountText).join('\n');

  Future<void> show(Json result, [Json? input]) async {
    final action = await openDebtPage<({Json copy, bool recalculate})>(
      context,
      _Results(widget.api, widget.calendar, result, {
        for (final d in portfolio) d.id: d.name,
      }, input),
    );
    if (!mounted) return;
    setState(() => version++);
    if (action == null) return;
    if (action.recalculate) {
      setState(() => busy = true);
      try {
        final fresh = await widget.api.debts();
        if (!mounted) return;
        portfolio = fresh;
      } on ApiError catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(e.message)));
        }
        return;
      } finally {
        if (mounted) setState(() => busy = false);
      }
    }
    final copy = action.copy;
    final p = copy['assumptions'] as Json;
    final selected = rows(copy, 'debts').map((v) => v['id']).toSet();
    form.currentState?.reset();
    change(() {
      parentId = copy['id'] as String;
      final resource = copy['plan_resource'] as Json?;
      planId = resource?['plan_id'] as String?;
      planRevision = resource?['revision'] as int?;
      planHorizon = resource == null ? null : p['months'] as int;
      planName = planError = null;
      forecastVersion = fromPlan ? null : p['forecast_version'] as String?;
      ids
        ..clear()
        ..addAll(active.where((d) => selected.contains(d.id)).map((d) => d.id));
      date = action.recalculate
          ? widget.calendar.today
          : DateTime.parse(p['as_of'] as String);
      months.text = p['months'].toString();
      budget.text = fromPlan ? '' : amountText(p['monthly_budget'] as String?);
      byMonth = !fromPlan && p['budgets'] != null;
      budgets.text = fromPlan ? '' : _lines(p['budgets']);
      extra.text = amountText(p['extra'] as String? ?? '0.00');
      monthly.text = _lines(p['extras']);
      mode = ExtraMode.fromParameters(p);
      redirect = p['redirect'] == true;
      for (final entry in protected.entries) {
        entry.value.text = amountText(p[entry.key] as String? ?? '0.00');
      }
    });
    if (scroll.hasClients) scroll.jumpTo(0);
    if (action.recalculate && fromPlan) await usePlan();
  }

  int? get horizon => int.tryParse(months.text.trim(), radix: 10);

  String? amount(String text) {
    final v = decimal(text);
    return v == null || v.startsWith('-') ? null : v;
  }

  List<String>? series(String text) {
    final values = text.trim().split(RegExp(r'\s+')).map(amount).toList();
    if (values.length != horizon || values.contains(null)) return null;
    return values.cast<String>();
  }

  Json? input() {
    final n = horizon;
    if (ids.isEmpty ||
        ids.length > 20 ||
        n == null ||
        n < 1 ||
        n > limit ||
        !fromPlan && protected.values.any((c) => amount(c.text) == null)) {
      return null;
    }
    final fixedBudget = byMonth ? '0.00' : amount(budget.text);
    final perMonth = byMonth ? series(budgets.text) : null;
    final extras = mode == ExtraMode.monthly ? series(monthly.text) : null;
    final fixed = mode == ExtraMode.none ? '0.00' : amount(extra.text);
    if (!fromPlan && (fixedBudget == null || byMonth && perMonth == null) ||
        mode == ExtraMode.monthly && extras == null ||
        mode == ExtraMode.fixed && fixed == null) {
      return null;
    }
    return {
      'parent_id': ?parentId,
      'plan_id': ?planId,
      'debt_ids': ids.toList(),
      'parameters': {
        'as_of': isoDay(date),
        'months': n,
        if (!fromPlan) ...{
          'monthly_budget': fixedBudget,
          'budgets': ?perMonth,
          'forecast_version': ?forecastVersion,
          for (final e in protected.entries) e.key: amount(e.value.text),
        },
        if (mode == ExtraMode.fixed || mode == ExtraMode.none) 'extra': fixed,
        'extras': ?extras,
        'redirect': transfer,
      },
    };
  }

  void change([VoidCallback? update]) {
    debounce?.cancel();
    final ticket = ++generation;
    setState(() {
      update?.call();
      error = previewError = null;
      preview = null;
      pending = null;
      final draft = input();
      loading = draft != null;
      if (draft != null) {
        debounce = Timer(const Duration(milliseconds: 400), () async {
          try {
            pending = simulate(draft);
            final run = await pending!;
            if (!mounted || ticket != generation) return;
            setState(() {
              pending = null;
              preview = run;
              loading = false;
            });
          } on ApiError catch (e) {
            if (!mounted || ticket != generation) return;
            setState(() {
              pending = null;
              previewError = message(e);
              loading = false;
            });
          }
        });
      }
    });
  }

  Future<void> calculate() async {
    if (busy) return;
    final valid = form.currentState!.validate();
    final draft = input();
    if (!valid || draft == null) {
      setState(
        () => error = ids.isEmpty || ids.length > 20
            ? 'Выберите от 1 до 20 долгов.'
            : 'Проверьте период, бюджет и суммы в дополнительных настройках.',
      );
      return;
    }
    FocusScope.of(context).unfocus();
    debounce?.cancel();
    final ticket = ++generation;
    final inFlight = pending;
    pending = null;
    setState(() {
      busy = true;
      loading = false;
      error = previewError = null;
    });
    try {
      final result = preview ?? await (inFlight ?? simulate(draft));
      if (!mounted || ticket != generation) return;
      preview = result;
      await show(result, draft);
    } on ApiError catch (e) {
      if (mounted && ticket == generation) setState(() => error = message(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget seriesField(TextEditingController c) => TextFormField(
    controller: c,
    minLines: 3,
    maxLines: 8,
    decoration: const InputDecoration(
      hintText: 'По одной сумме в строке, начиная с месяца расчёта',
    ),
    onChanged: (_) => change(),
    validator: (v) => series(v!) == null
        ? 'Укажите одну неотрицательную сумму на каждый месяц.'
        : null,
  );

  Widget settings() => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    title: const Text(
      'Дополнительные настройки',
      style: TextStyle(fontWeight: FontWeight.w700),
    ),
    subtitle: Text(mode.label, style: hint),
    leading: const Icon(Icons.tune_rounded, color: pine),
    maintainState: true,
    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      smallGap,
      DebtChoice(
        'Режим расчёта доплаты',
        {for (final v in ExtraMode.values) v.name: v.label},
        mode.name,
        (v) => change(() => mode = ExtraMode.values.byName(v)),
      ),
      gap,
      if (mode == ExtraMode.fixed) ...[
        const Label('Ежемесячная доплата'),
        AmountField(extra, zero: true, onChanged: (_) => change()),
        smallGap,
        const Text(
          'Доплата ограничена доступным остатком бюджета.',
          style: hint,
        ),
      ] else if (mode == ExtraMode.monthly) ...[
        const Label('Доплаты по месяцам'),
        seriesField(monthly),
      ] else
        Text(
          mode == ExtraMode.none
              ? 'Только обязательные платежи. Доплата 0,00 ₽, перенос выключен.'
              : 'После обязательных платежей и защищённых сумм доступный остаток пойдёт на досрочное погашение.',
          style: hint,
        ),
      gap,
      if (!fromPlan) ...[
        const Text('Защищённые суммы', style: section),
        for (final entry in protected.entries) ...[
          gap,
          Label(
            const {
              'reserve': 'Резерв',
              'goals': 'Накопления на цели',
              'uncertainty': 'Непредвиденные расходы',
            }[entry.key]!,
          ),
          AmountField(entry.value, zero: true, onChanged: (_) => change()),
        ],
        gap,
      ],
    ],
  );

  Widget editor() {
    final total = active
        .where((d) => ids.contains(d.id))
        .fold(BigInt.zero, (sum, d) => sum + kopecks(d.principal));
    return Form(
      key: form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (parentId != null) ...[
            const Notice(
              'Копия расчёта. Проверьте дату и выбранные долги. Закрытые долги исключены, остатки обновятся.',
              error: false,
            ),
            gap,
          ],
          Panel(
            children: [
              const Text('Выберите долги', style: section),
              smallGap,
              for (final d in active)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: LayoutBuilder(
                    builder: (_, size) {
                      final name = Text(d.name);
                      final amount = Text(
                        rub(d.principal),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      );
                      if (size.maxWidth <
                          335 * MediaQuery.textScalerOf(context).scale(1)) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [name, amount],
                        );
                      }
                      return Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        spacing: 8,
                        children: [name, amount],
                      );
                    },
                  ),
                  value: ids.contains(d.id),
                  onChanged: (v) => change(() {
                    if (v!) {
                      ids.add(d.id);
                    } else {
                      ids.remove(d.id);
                    }
                  }),
                ),
              const Divider(color: mist),
              Metric('Общая задолженность', rubFromKopecks(total), color: pine),
            ],
          ),
          gap,
          if (fromPlan) ...[
            Panel(
              color: mist,
              children: [
                Text('По плану · V$planRevision', style: section),
                if (planName != null) Text(planName!),
                smallGap,
                const Text(
                  'Бюджет на каждый месяц рассчитает сервер с учётом расходов, защищённых денег и платежей по другим долгам.',
                  style: hint,
                ),
                TextButton(
                  onPressed: usePlan,
                  child: const Text('Обновить план'),
                ),
                TextButton(
                  onPressed: manual,
                  child: const Text('Задать бюджет вручную'),
                ),
              ],
            ),
          ] else
            OutlinedButton.icon(
              onPressed: usePlan,
              icon: const Icon(Icons.event_note_outlined),
              label: const Text('Взять суммы из плана'),
            ),
          if (planError != null) Notice(planError!),
          gap,
          LayoutBuilder(
            builder: (_, size) {
              final fields = [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Label('Дата расчёта'),
                    if (fromPlan)
                      Text(localDay(date), style: section)
                    else
                      DateField(
                        date,
                        (v) => change(() => date = v),
                        today: today,
                        last: DateTime(9949, 12, 31),
                      ),
                  ],
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Label('Период расчёта'),
                    TextFormField(
                      controller: months,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => change(),
                      decoration: const InputDecoration(suffixText: 'мес.'),
                      validator: (_) {
                        final n = horizon;
                        return n == null || n < 1 || n > limit
                            ? 'Укажите от 1 до $limit мес.'
                            : null;
                      },
                    ),
                  ],
                ),
              ];
              if (size.maxWidth <
                  352 * MediaQuery.textScalerOf(context).scale(1)) {
                return Column(children: [fields.first, gap, fields.last]);
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 6, child: fields.first),
                  const SizedBox(width: 12),
                  Expanded(flex: 5, child: fields.last),
                ],
              );
            },
          ),
          gap,
          if (!fromPlan) ...[
            const Label(
              'Сколько вы готовы ежемесячно направлять на погашение долгов?',
            ),
            if (byMonth) ...[
              const Label('Бюджеты по месяцам'),
              seriesField(budgets),
              TextButton(
                onPressed: () => change(() => byMonth = false),
                child: const Text('Задать единый бюджет'),
              ),
            ] else
              AmountField(budget, zero: true, onChanged: (_) => change()),
            smallGap,
            const Text(
              'Укажите общую сумму, включающую обязательные платежи и досрочное погашение.',
              style: hint,
            ),
            gap,
          ] else
            Text('Горизонт плана · до $limit мес.', style: hint),
          if (loading)
            const LinearProgressIndicator()
          else if (previewError != null)
            Notice(previewError!, retry: change)
          else if (preview != null) ...[
            _Breakdown(preview!),
            if (preview!['plan_resource'] case final Json resource)
              _PlanResource(resource),
          ],
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text(
              'Сохранять сумму ежемесячных выплат после закрытия отдельных долгов',
            ),
            subtitle: Text(
              mode == ExtraMode.none
                  ? 'Перенос недоступен без досрочного погашения.'
                  : 'После погашения одного долга освободившиеся деньги будут направляться на оставшиеся долги.',
            ),
            value: transfer,
            onChanged: mode == ExtraMode.none
                ? null
                : (v) => change(() => redirect = v),
          ),
          settings(),
          gap,
          if (error != null) ...[Notice(error!), gap],
          Primary(
            'Сравнить стратегии',
            calculate,
            busy: busy,
            icon: Icons.compare_arrows_rounded,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Способы погашения')),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: AbsorbPointer(
            absorbing: busy,
            child: SingleChildScrollView(
              controller: scroll,
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 36),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (active.isNotEmpty) ...[editor(), gap],
                  const Text('Сохранённые расчёты', style: section),
                  PagedList<Json>(
                    key: ValueKey(version),
                    fetch: widget.api.debtScenarios,
                    empty: const Text('Пока нет расчётов.', style: hint),
                    item: (item) => ListTile(
                      title: Text(item['name'] as String),
                      subtitle: Text(
                        strategies[item['accepted_strategy']] ?? 'Сохранён',
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => show(item),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _Breakdown extends StatelessWidget {
  const _Breakdown(this.run);
  final Json run;
  @override
  Widget build(BuildContext context) {
    final results = optionsOf(run);
    final first = results.first.months.first;
    final budget = budgetAt(run['assumptions'] as Json, 0);
    final protected = kopecks(budget) - kopecks(first['available'] as String);
    final extras = {
      for (final r in results) r.code: r.months.first['extra'] as String,
    };
    final short = results.first.deficit;
    return Panel(
      color: mist,
      children: [
        const Text('Распределение бюджета', style: section),
        Text(monthName(first['month'] as String), style: hint),
        smallGap,
        Metric(
          run['plan_resource'] == null
              ? 'Ежемесячный бюджет'
              : 'На выбранные долги',
          rub(budget),
        ),
        Metric('Обязательные платежи', rub(first['minimum'] as String)),
        if (run['plan_resource'] == null)
          Metric('Защищённые суммы', rubFromKopecks(protected)),
        const Divider(color: Colors.white),
        if (extras.values.toSet().length == 1)
          Metric('Досрочное погашение', rub(extras.values.first), color: pine)
        else ...[
          const Label('Досрочное погашение'),
          for (final e in extras.entries)
            Metric(strategies[e.key]!, rub(e.value), color: pine),
        ],
        if (!results.first.feasible && short == first) ...[
          const Text(
            'Недостаточно средств',
            style: TextStyle(color: danger, fontWeight: FontWeight.w800),
          ),
          Metric(
            'Не хватает',
            rub(first['shortfall'] as String),
            color: danger,
          ),
        ],
        ...warnings(
          results
              .expand((r) => r.warnings)
              .where(
                (w) =>
                    w != 'REDIRECT_AVAILABLE' &&
                    (w != 'INSUFFICIENT_FOR_MINIMUM' || short != first),
              ),
        ),
      ],
    );
  }
}
