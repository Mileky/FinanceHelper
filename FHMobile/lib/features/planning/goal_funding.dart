import 'package:material_ui/material_ui.dart';

import '../../core/network/errors.dart';
import 'goal_contribution.dart';
import 'goal_forecast.dart';
import 'plan_editor.dart';
import 'plan_screen.dart';
import 'planning_ui.dart';

typedef _Funding = ({
  GoalContribution contribution,
  Json row,
  Map<String, String> names,
});

class GoalFunding extends StatefulWidget {
  const GoalFunding(
    this.api,
    this.calendar,
    this.goal,
    this.accounts,
    this.reload, {
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final Goal goal;
  final List<Account> accounts;
  final void Function([ReviewResult? result]) reload;
  @override
  State<GoalFunding> createState() => _GoalFundingState();
}

class _GoalFundingState extends State<GoalFunding>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  Goal get goal => widget.goal;
  FinanceApi get api => widget.api;
  late final data = load();
  Account? selected;
  bool busy = false;
  String? error;

  Future<_Funding> load() async {
    final day = widget.calendar.today;
    final (goals, event) = await (
      api.goalForecasts(day),
      api.goalContribution(goal, day),
    ).wait;
    final row = goals.where((g) => g['id'] == goal.id).firstOrNull;
    if (row == null ||
        row['revision'] != goal.revision ||
        row['allocated'] != goal.allocated) {
      throw const ApiError('FINANCE_CONFLICT', status: 409);
    }
    final f = row['current_forecast'];
    if (f is! Json || f['as_of'] != isoDay(day)) {
      throw const ApiError('INVALID_RESPONSE');
    }
    final contribution = GoalContribution(goal, f, event, widget.accounts, day);
    selected = contribution.choices.firstOrNull;
    return (
      contribution: contribution,
      row: row,
      names: {for (final g in goals) g['id'] as String: g['name'] as String},
    );
  }

  Future<void> contribute(GoalContribution c, Account account) async {
    if (c.forecast['as_of'] != isoDay(widget.calendar.today)) {
      widget.reload(ReviewResult.conflict);
      return;
    }
    final amount = c.total(account);
    final delta = c.increment(account);
    final result = await review(
      context,
      'Пополнить цель?',
      [
        '${goal.name} · ${rub(fromKopecks(delta))}',
        'Счёт «${account.name}»',
        'Закреплено на счёте\n${rub(fromKopecks(c.current(account)))} → ${rub(amount)}',
        'Всего на цели\n${rub(goal.allocated)} → ${rub(fromKopecks(kopecks(goal.allocated) + delta))}',
        'Свободно после взноса  ${rub(fromKopecks(kopecks(account.available) - delta))}',
        'Баланс останется ${rub(account.balance)}. Перевода и расхода не будет.',
      ].join('\n\n'),
      'Закрепить',
      (key, _) async {
        await api.allocate(goal, account.id, amount, key);
      },
    );
    if (!mounted || result == ReviewResult.cancelled) return;
    if (result == ReviewResult.saved) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'На цель «${goal.name}» добавлено ${rub(fromKopecks(delta))}',
          ),
        ),
      );
    }
    widget.reload(result);
  }

  Future<void> plan([Json? proposal]) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final calendar = widget.calendar;
      final Widget screen;
      if (proposal != null) {
        final preview = await api.previewPlan(proposal);
        screen = PlanScreen(api, calendar, preview, previewInput: proposal);
      } else {
        final current = await api.approvedPlan();
        screen = PlanEditor(
          api,
          calendar,
          source: current,
          contributionGoal: goal,
        );
      }
      if (!mounted) return;
      final saved = await openPage<PlanVersion>(context, screen);
      if (!mounted || saved == null) return;
      await openPage<void>(context, PlanScreen(api, calendar, saved));
      if (mounted) widget.reload();
    } on ApiError catch (e) {
      if (mounted) setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget setup() => OutlinedButton.icon(
    onPressed: busy ? null : () => plan(),
    icon: const Icon(Icons.event_repeat_rounded),
    label: const Text(
      'Настроить ежемесячный взнос',
      textAlign: TextAlign.center,
    ),
  );

  Widget topUp(GoalContribution c) {
    final account = selected;
    final event = c.event;
    final ready = account != null && c.limit > BigInt.zero;
    final paid = event != null && !event.pending;
    return Panel(
      children: [
        const Text('Взнос на этот месяц', style: section),
        smallGap,
        if (event != null) ...[
          Metric('По плану до ${localDay(event.due)}', rub(event.planned)),
          Metric('Уже внесено', rub(event.paid)),
          if (event.pending &&
              (!ready || c.increment(account) < kopecks(event.remaining)))
            Metric('Осталось внести', rub(event.remaining)),
        ] else if (ready)
          const Text(
            'Сумма подобрана по прогнозу с учётом свободных денег на счёте.',
            style: hint,
          ),
        if (ready) ...[
          gap,
          const Text('Можно внести сейчас', style: hint),
          Text(
            rub(fromKopecks(c.increment(account))),
            style: title.copyWith(color: pine),
          ),
          smallGap,
          ChoiceField(
            'Счёт для пополнения',
            {
              for (final a in c.choices)
                a.id: '${a.name} · свободно ${rub(a.available)}',
            },
            account.id,
            (id) => setState(
              () => selected = c.choices.firstWhere((a) => a.id == id),
            ),
            icon: Icons.account_balance_wallet_outlined,
          ),
          if (c.increment(account) < c.limit)
            const Text(
              'На счёте хватает только на часть взноса. Остаток можно внести с другого счёта.',
              style: hint,
            )
          else if (event != null && c.limit < kopecks(event.remaining))
            const Text(
              'Взнос ограничен прогнозом и остатком до цели.',
              style: hint,
            ),
          gap,
          Primary(
            'Пополнить цель',
            () => contribute(c, account),
            icon: Icons.savings_outlined,
          ),
        ] else ...[
          smallGap,
          Text(
            paid
                ? 'Взнос за этот месяц внесён.'
                : account == null
                ? 'На активных счетах нет свободных денег.'
                : c.forecast['monthly_available'] == null
                ? 'Для подбора взноса пока мало данных.'
                : 'Прогноз не предусматривает дополнительный взнос в этом месяце.',
            style: TextStyle(
              color: paid ? pine : muted,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
        smallGap,
        setup(),
        smallGap,
        const Text(
          'План создаёт напоминания. Каждый взнос вы подтверждаете отдельно.',
          style: hint,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return FutureBuilder<_Funding>(
      future: data,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Notice(
                  snapshot.error is ApiError &&
                          (snapshot.error as ApiError).code ==
                              'FINANCE_CONFLICT'
                      ? 'Данные цели изменились. Обновите расчёт.'
                      : 'Подбор взноса недоступен. Деньги можно закрепить вручную.',
                  retry: () => widget.reload(),
                ),
                if (goal.active && goal.missing != '0.00') setup(),
                if (error != null) Notice(error!),
              ],
            ),
          );
        }
        if (!snapshot.hasData) return const LinearProgressIndicator();
        final value = snapshot.requireData;
        return AbsorbPointer(
          absorbing: busy,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (goal.active && goal.missing != '0.00') ...[
                topUp(value.contribution),
                gap,
              ],
              Panel(
                children: [
                  GoalForecast(
                    value.row,
                    names: value.names,
                    preview: goal.active ? plan : null,
                  ),
                  if (busy) const LinearProgressIndicator(),
                  if (error != null) Notice(error!),
                ],
              ),
              gap,
            ],
          ),
        );
      },
    );
  }
}
