import 'package:material_ui/material_ui.dart';

import '../../core/network/debt_models.dart';
import '../../core/network/errors.dart';
import '../planning/plan_screen.dart';
import '../planning/planning_ui.dart';
import 'debt_comparison.dart' show strategies;
import 'debt_plan_screen.dart';

class RedirectOffers extends StatefulWidget {
  const RedirectOffers(this.api, this.calendar, {this.debtId, super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  final String? debtId;
  @override
  State<RedirectOffers> createState() => _RedirectOffersState();
}

class _RedirectOffersState extends State<RedirectOffers> {
  late var offers = widget.api.debtRedirects();
  void reload() => setState(() {
    offers = widget.api.debtRedirects();
  });
  Future<void> open(DebtRedirect offer) async {
    await openPage<void>(
      context,
      DebtRedirectScreen(widget.api, widget.calendar, offer.id),
    );
    if (mounted) reload();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<DebtRedirect>>(
    future: offers,
    builder: (_, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const LinearProgressIndicator();
      }
      if (snapshot.hasError) {
        return Notice('Не удалось проверить переносы платежей.', retry: reload);
      }
      final active = snapshot.requireData.where(
        (o) =>
            (o.open || o.proposed) &&
            (widget.debtId == null || o.debtId == widget.debtId),
      );
      if (active.isEmpty) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final offer in active) ...[
            Panel(
              color: mist,
              children: [
                Text(
                  offer.open ? 'Освободился платёж' : 'Предложен перенос',
                  style: section,
                ),
                smallGap,
                Text(offer.name),
                Metric('Освободилось в месяц', rub(offer.amount), color: pine),
                Metric('Первый месяц', monthName(offer.firstMonth)),
                TextButton.icon(
                  onPressed: () => open(offer),
                  icon: const Icon(Icons.arrow_forward_rounded),
                  label: Text(
                    offer.open
                        ? 'Рассмотреть перенос'
                        : 'Проверить предложение',
                  ),
                ),
              ],
            ),
            gap,
          ],
        ],
      );
    },
  );
}

typedef _Transfer = ({DebtRedirect offer, List<Debt> debts});

class DebtRedirectScreen extends StatefulWidget {
  const DebtRedirectScreen(this.api, this.calendar, this.id, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  final String id;
  @override
  State<DebtRedirectScreen> createState() => _DebtRedirectScreenState();
}

class _DebtRedirectScreenState extends State<DebtRedirectScreen> {
  late var data = load();
  final amount = TextEditingController();
  final form = GlobalKey<FormState>();
  String strategy = '', target = '';
  String? notice;
  bool busy = false;

  @override
  void dispose() {
    amount.dispose();
    super.dispose();
  }

  Future<_Transfer> load() async {
    final offer = await widget.api.debtRedirect(widget.id);
    final debts = offer.open ? await widget.api.debts() : const <Debt>[];
    if (mounted) {
      amount.text = amountText(offer.amount);
      strategy = offer.strategy ?? '';
      target = '';
    }
    return (offer: offer, debts: debts);
  }

  void reload([String? message]) => setState(() {
    notice = message;
    data = load();
  });

  Future<void> calculate(_Transfer data) async {
    if (busy || !form.currentState!.validate()) return;
    if (strategy.isEmpty && target.isEmpty) {
      setState(() => notice = 'Выберите стратегию или укажите долг вручную.');
      return;
    }
    FocusScope.of(context).unfocus();
    final request = DebtPlanRequest.redirect(
      widget.id,
      amount: decimal(amount.text)!,
      strategy: strategy.isEmpty ? null : strategy,
      target: target.isEmpty ? null : target,
    );
    final outcome = await openPage<DebtPlanOutcome>(
      context,
      DebtPlanScreen(widget.api, widget.calendar, request, {
        for (final d in data.debts) d.id: d.name,
      }),
    );
    if (mounted && outcome != null) reload();
  }

  Future<void> dismiss(DebtRedirect offer) async {
    final result = await review(
      context,
      'Отказаться от переноса?',
      'Платёж по долгу «${offer.name}» не будет перенесён. Это предложение больше не появится. План останется прежним.',
      'Отказаться',
      (key, _) async {
        await widget.api.dismissDebtRedirect(offer.id, key);
      },
      destructive: true,
    );
    if (!mounted || result == ReviewResult.cancelled) return;
    if (result == ReviewResult.saved) {
      Navigator.pop(context);
    } else {
      reload(reviewNotice(result));
    }
  }

  Future<void> showProposal(String id) async {
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      var proposal = await widget.api.version(id);
      if (proposal.stale && proposal.status == 'PROPOSED') {
        final approved = await widget.api.approvedPlan();
        if (approved?.parameters['parent_id'] == id) proposal = approved!;
      }
      if (!mounted) return;
      await openPage<void>(
        context,
        PlanScreen(widget.api, widget.calendar, proposal),
      );
      if (mounted) reload();
    } on ApiError catch (e) {
      if (mounted) reload(e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Перенос платежа')),
    body: LoadedBody(data, reload, (value) {
      final o = value.offer;
      final names = {
        for (final d in value.debts)
          if (!d.closed && d.id != o.debtId && d.principal != '0.00')
            d.id: d.name,
      };
      final today = isoDay(widget.calendar.today).substring(0, 7);
      final start = o.firstMonth.compareTo(today) < 0 ? today : o.firstMonth;
      return Body(
        children: [
          Panel(
            color: mist,
            children: [
              Text(o.name, style: section),
              const Text('Закрытый долг', style: hint),
              gap,
              Metric('Платёж в месяц', rub(o.amount), color: pine),
              Metric('Первый месяц', monthName(o.firstMonth)),
              if (o.open && start != o.firstMonth)
                Text(
                  'Начнём с текущего месяца. Прошедшие месяцы пропускаются.',
                  style: hint,
                ),
            ],
          ),
          gap,
          if (notice != null) ...[Notice(notice!), gap],
          if (o.open) ...[
            const Text(
              'Выберите, на какой долг направить освободившиеся деньги. В расчёт войдёт только разница сверх уже запланированной доплаты.',
              style: hint,
            ),
            gap,
            Form(
              key: form,
              child: Panel(
                children: [
                  const Label('Сумма в месяц'),
                  AmountField(
                    amount,
                    onChanged: (_) => setState(() => notice = null),
                  ),
                  gap,
                  ChoiceField(
                    'Стратегия',
                    const {'': 'Без стратегии', ...strategies},
                    strategy,
                    (s) => setState(() {
                      strategy = s;
                      target = '';
                      notice = null;
                    }),
                  ),
                  gap,
                  ChoiceField(
                    'Долг для погашения',
                    {
                      '': strategy.isEmpty ? 'Выбрать долг' : 'По стратегии',
                      ...names,
                    },
                    target,
                    (id) => setState(() {
                      target = id;
                      notice = null;
                    }),
                    icon: Icons.account_balance_outlined,
                  ),
                  if (target.isNotEmpty) ...[
                    smallGap,
                    const Text(
                      'Выбранный долг имеет приоритет над стратегией.',
                      style: hint,
                    ),
                  ] else if (strategy.isNotEmpty &&
                      strategy == o.strategy &&
                      names[o.target] != null &&
                      decimal(amount.text) == o.amount) ...[
                    smallGap,
                    Metric('Предлагаемый долг', names[o.target]!),
                  ],
                ],
              ),
            ),
            gap,
            Primary('Рассчитать выгоду', () => calculate(value)),
            TextButton(
              onPressed: () => dismiss(o),
              child: const Text('Отказаться от переноса'),
            ),
          ] else if (o.proposed) ...[
            const Text(
              'Перенос включён в предложение плана. Откройте его, чтобы проверить распределение и статус утверждения.',
              style: hint,
            ),
            gap,
            Primary(
              'Открыть предложение',
              () => showProposal(o.proposal!),
              busy: busy,
            ),
          ] else
            Notice(
              o.status == 'DISMISSED'
                  ? 'Вы отказались от этого переноса.'
                  : 'Перенос больше не актуален.',
              error: false,
            ),
        ],
      );
    }),
  );
}
