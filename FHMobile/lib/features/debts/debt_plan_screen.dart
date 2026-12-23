import 'package:material_ui/material_ui.dart';

import '../../core/network/debt_models.dart';
import '../../core/network/errors.dart';
import '../planning/plan_reports.dart' show PayoffComparison;
import '../planning/plan_screen.dart';
import '../planning/planning_ui.dart';
import 'debt_comparison.dart' show strategies;
import 'debt_ui.dart' show warnings;

const _alternatives = {
  'AS_REQUESTED': 'По выбранным условиям',
  'REDUCE_EXTRA': 'Уменьшить доплату',
  'REDUCE_DISCRETIONARY': 'Сократить необязательные расходы',
};

Json? _highlightMonth(List<Json> months) =>
    months.where((m) => m['shortfall'] != '0.00').firstOrNull ??
    months.where((m) => m['requested'] != '0.00').firstOrNull ??
    months.firstOrNull;

enum DebtPlanOutcome { recalculate, changed }

class DebtPlanScreen extends StatefulWidget {
  const DebtPlanScreen(
    this.api,
    this.calendar,
    this.request,
    this.names, {
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final DebtPlanRequest request;
  final Map<String, String> names;
  @override
  State<DebtPlanScreen> createState() => _DebtPlanScreenState();
}

class _DebtPlanScreenState extends State<DebtPlanScreen> {
  late var data = load();
  final goals = <String, String>{};
  bool busy = false, conflict = false;
  String? notice;
  bool get redirect => widget.request.redirect;

  Future<DebtPlanPreview> load() async {
    final preview = await widget.api.previewDebtPlan(widget.request);
    if (widget.request.fields['basis'] != null &&
        widget.request.fields['basis'] != preview.basis) {
      throw const ApiError('FINANCE_CONFLICT', status: 409);
    }
    if (preview.options.any((o) => rows(o, 'goals').isNotEmpty)) {
      try {
        for (final g in await widget.api.goals()) {
          goals[g.id] = g.name;
        }
      } on ApiError catch (_) {}
    }
    return preview;
  }

  String debtName(String id) =>
      widget.names[id] ?? 'Долг · ${id.split('-').first}';

  Future<void> apply(DebtPlanPreview preview, Json option) async {
    if (busy || conflict || option['feasible'] != true) return;
    final code = option['code'] as String;
    final first = _highlightMonth(rows(option, 'months'));
    late PlanVersion proposal;
    setState(() => busy = true);
    final result = await review(
      context,
      'Создать предложение плана?',
      [
        if (strategies[preview.strategy] case final String label) label,
        if (preview.target != null) 'Назначение · ${debtName(preview.target!)}',
        _alternatives[code]!,
        if (first != null)
          '${monthName(first['month'])} · доплата ${money(first, 'planned')}',
        if (redirect)
          'Перенос · ${money(widget.request.fields, 'amount')} в месяц',
        if (code == 'REDUCE_DISCRETIONARY')
          'В предложении уменьшатся необязательные расходы.',
        'План нужно будет утвердить отдельно. Деньги останутся на счетах, графики кредиторов сохранятся.',
      ].join('\n'),
      'Создать предложение',
      (key, _) async {
        proposal = await widget.api.applyDebtPlan(
          widget.request,
          preview.basis,
          code,
          key,
        );
      },
      handleConflict: (e) => e.status == 409,
    );
    if (!mounted) return;
    if (result == ReviewResult.saved) {
      await openPage<void>(
        context,
        PlanScreen(widget.api, widget.calendar, proposal),
      );
      if (mounted) Navigator.pop(context, DebtPlanOutcome.changed);
      return;
    }
    setState(() {
      busy = false;
      conflict = result == ReviewResult.conflict;
      notice = reviewNotice(result);
    });
  }

  void recalculate() => Navigator.pop(context, DebtPlanOutcome.recalculate);

  Widget stale() => Body(
    children: [
      Notice(
        redirect
            ? 'Предложение или условия плана изменились. Обновите перенос и рассчитайте выгоду ещё раз.'
            : 'Расчёт устарел. Изменились дата, долги или финансовый план. Проверьте условия и сохраните новый расчёт на сегодня.',
      ),
      gap,
      Primary(
        redirect ? 'Обновить перенос' : 'Пересчитать стратегию',
        recalculate,
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(redirect ? 'Выгода переноса' : 'Изменения в плане'),
    ),
    body: FutureBuilder<DebtPlanPreview>(
      future: data,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final error = snapshot.error;
        if (conflict || (error is ApiError && error.status == 409)) {
          return stale();
        }
        if (error != null) {
          return Body(
            children: [
              Notice(
                error is ApiError
                    ? error.message
                    : 'Не удалось прочитать расчёт.',
                retry: () => setState(() {
                  data = load();
                }),
              ),
            ],
          );
        }
        final p = snapshot.requireData;
        final blocked = p.warnings.any(
          const {
            'ALREADY_PLANNED',
            'PROTECTED_PAYMENTS_AT_RISK',
            'INSUFFICIENT_FOR_MINIMUM',
            'NO_ELIGIBLE_DEBT',
          }.contains,
        );
        final allowed = p.options.where(
          (o) =>
              !blocked &&
              o['feasible'] == true &&
              _alternatives.containsKey(o['code']),
        );
        final months = p.options.isEmpty
            ? <Json>[]
            : rows(p.options.first, 'months');
        final shortage = months
            .where((m) => kopecks(m['shortfall']) > BigInt.zero)
            .firstOrNull;
        return AbsorbPointer(
          absorbing: busy,
          child: Body(
            children: [
              Panel(
                color: mist,
                children: [
                  Text(
                    redirect
                        ? 'Перенос платежа'
                        : strategies[p.strategy] ?? 'Стратегия погашения',
                    style: title,
                  ),
                  if (p.target != null)
                    Metric('Куда направить', debtName(p.target!)),
                  if (redirect)
                    Metric('В месяц', money(widget.request.fields, 'amount')),
                  if (months.isNotEmpty)
                    Metric(
                      'Период',
                      months.length == 1
                          ? monthName(months.first['month'])
                          : '${monthName(months.first['month'])} — ${monthName(months.last['month'])}',
                    ),
                  smallGap,
                  const Text(
                    'Это предварительный расчёт. Обязательные платежи сохранятся. Для изменения плана потребуется отдельное утверждение.',
                    style: hint,
                  ),
                ],
              ),
              if (shortage != null) ...[
                gap,
                Panel(
                  color: const Color(0xffffefeb),
                  children: [
                    Text(
                      'Нехватка · ${monthName(shortage['month'])}',
                      style: section.copyWith(color: danger),
                    ),
                    smallGap,
                    Metric('Нужно на доплату', money(shortage, 'requested')),
                    Metric('Доступно', money(shortage, 'available')),
                    Metric(
                      'Из них уже в плане',
                      money(shortage, 'already_planned'),
                    ),
                    Metric(
                      'Не хватает',
                      money(shortage, 'shortfall'),
                      color: danger,
                    ),
                  ],
                ),
              ],
              ...warnings(
                p.warnings.where(
                  (w) => shortage == null || w != 'INSUFFICIENT_FUNDS',
                ),
              ),
              if (notice != null) ...[gap, Notice(notice!)],
              if (p.options.length > 1) ...[
                gap,
                const Text('Варианты распределения', style: section),
              ],
              for (final option in p.options) ...[
                gap,
                _Option(
                  option,
                  goals,
                  debtName,
                  allowed.contains(option) ? () => apply(p, option) : null,
                ),
              ],
              if (allowed.isEmpty && p.warnings.isEmpty) ...[
                gap,
                const Notice(
                  'Выполнимых вариантов нет. Измените сумму доплаты или параметры плана.',
                ),
              ],
              gap,
              TextButton(
                onPressed: redirect
                    ? () => Navigator.pop(context)
                    : recalculate,
                child: Text(
                  redirect
                      ? 'Изменить сумму или долг'
                      : 'Изменить условия расчёта',
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}

class _Option extends StatelessWidget {
  const _Option(this.data, this.goals, this.debtName, this.apply);
  final Json data;
  final Map<String, String> goals;
  final String Function(String) debtName;
  final VoidCallback? apply;

  String change(Json m, String key) =>
      '${money(m, '${key}_before')} → ${money(m, '${key}_after')}';

  List<Widget> impact(Json m, {bool summary = false}) => [
    Text(monthName(m['month']), style: section),
    if (!summary || m['shortfall'] == '0.00') ...[
      Metric('Запрошено', money(m, 'requested')),
      Metric('Доступно с учётом плана', money(m, 'available')),
      Metric('Уже в плане', money(m, 'already_planned')),
      if (m['shortfall'] != '0.00')
        Metric('Исходная нехватка', money(m, 'shortfall'), color: danger),
    ],
    Metric('Доплата по варианту', money(m, 'planned'), color: pine),
    Metric('Необязательные расходы', change(m, 'discretionary')),
    Metric('Остаток к концу месяца', change(m, 'closing')),
  ];

  @override
  Widget build(BuildContext context) {
    final months = rows(data, 'months');
    final payoffs = rows(data, 'debt_payoffs');
    final targets = rows(data, 'goals');
    final first = _highlightMonth(months);
    final saving = data['interest_saved'] as String?;
    final higher = saving?.startsWith('-') ?? false;
    return Panel(
      children: [
        Text(_alternatives[data['code']] ?? 'Вариант расчёта', style: section),
        smallGap,
        if (saving == null)
          const Text(
            'Экономия на процентах неизвестна. Не хватает данных о ставке или составе платежей.',
            style: hint,
          )
        else
          Metric(
            higher
                ? 'Дополнительные проценты за период'
                : 'Экономия на процентах за период',
            rub(saving.replaceFirst('-', '')),
            color: higher ? danger : pine,
          ),
        if (first != null) ...[
          const Divider(color: mist, height: 24),
          ...impact(first, summary: true),
        ],
        if (months.length > 1)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            title: const Text('Все месяцы'),
            children: [
              for (final m in months) ...[...impact(m), gap],
            ],
          ),
        if (payoffs.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            title: const Text('Сроки погашения'),
            children: [
              for (final p in payoffs)
                PayoffComparison(
                  debtName(p['debt_id']),
                  p,
                  againstCurrent: true,
                ),
            ],
          ),
        if (targets.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            title: const Text('Влияние на цели'),
            children: [
              for (final g in targets) ...[
                Text(
                  goals[g['goal_id']] ??
                      'Цель · ${(g['goal_id'] as String).split('-').first}',
                  style: section,
                ),
                Metric(
                  'Накопления',
                  '${money(g, 'before')} → ${money(g, 'after')}',
                ),
                Metric(
                  'Срок сейчас',
                  g['before_date'] == null
                      ? 'Вне горизонта'
                      : displayDate(g['before_date']),
                ),
                Metric(
                  'Новый срок',
                  g['after_date'] == null
                      ? 'Вне горизонта'
                      : displayDate(g['after_date']),
                ),
                gap,
              ],
            ],
          ),
        gap,
        if (apply != null)
          Primary('Выбрать вариант', apply, key: ValueKey<String>(data['code']))
        else
          const Text(
            'Вариант недоступен',
            style: TextStyle(color: danger, fontWeight: FontWeight.w700),
          ),
      ],
    );
  }
}
