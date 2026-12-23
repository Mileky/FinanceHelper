import 'package:material_ui/material_ui.dart';

import 'fund_editor.dart';
import 'fund_screen.dart';
import 'plan_shelf.dart';
import 'planning_ui.dart';

class PlanningScreen extends StatelessWidget {
  const PlanningScreen(this.api, this.calendar, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 2,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Цели и план'),
        bottom: const TabBar(
          tabs: [
            Tab(text: 'Накопления'),
            Tab(text: 'Финансовый план'),
          ],
        ),
      ),
      body: TabBarView(
        children: [_Savings(api, calendar), PlanShelf(api, calendar)],
      ),
    ),
  );
}

class _Savings extends StatefulWidget {
  const _Savings(this.api, this.calendar);
  final FinanceApi api;
  final BusinessCalendar calendar;
  @override
  State<_Savings> createState() => _SavingsState();
}

class _SavingsState extends State<_Savings> {
  late var data = load();
  String? notice;
  Future<(List<Account>, List<Goal>, Reserve)> load() async {
    final api = widget.api;
    return (await api.accountChoices(), await api.goals(), await api.reserve());
  }

  void reload([ReviewResult? result]) {
    if (mounted) {
      setState(() {
        notice = reviewNotice(result);
        data = load();
      });
    }
  }

  Future<void> open([Goal? goal]) async {
    await openPage<void>(
      context,
      FundScreen(widget.api, widget.calendar, goalId: goal?.id),
    );
    reload();
  }

  Widget card(Fund f) {
    final goal = f is Goal ? f : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: Colors.white,
        clipBehavior: Clip.antiAlias,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          onTap: () => open(goal),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      radius: 20,
                      backgroundColor: mist,
                      child: Icon(
                        goal == null
                            ? Icons.shield_outlined
                            : Icons.flag_outlined,
                        color: pine,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(f.name, style: section),
                          if (goal != null)
                            Text(
                              goal.archived
                                  ? 'В архиве'
                                  : !f.active
                                  ? 'Достигнута'
                                  : goal.overdue
                                  ? 'Срок прошёл'
                                  : 'До ${localDay(goal.date)} · Приоритет ${f.priority}',
                              style: hint,
                            )
                          else if (!f.active)
                            const Text('Отключена · Настроить', style: hint)
                          else if ((f as Reserve).coverage != null)
                            Text(
                              'Запас на ${amountText(f.coverage)} мес.',
                              style: hint,
                            ),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right_rounded, color: muted),
                  ],
                ),
                if (f.active) ...[
                  gap,
                  TargetProgress(f),
                  if (goal != null && goal.missing != '0.00')
                    Metric('Нужно в месяц', rub(goal.monthly)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LoadedBody(data, reload, (d) {
    final (accounts, goals, reserve) = d;
    final active = goals.where((g) => g.active).toList()
      ..sort((a, b) => a.priority.compareTo(b.priority));
    final past = goals.where((g) => !g.active);
    String sum(String Function(Account) amount) => fromKopecks(
      accounts
          .where((a) => !a.archived)
          .fold<BigInt>(BigInt.zero, (v, a) => v + kopecks(amount(a))),
    );
    return RefreshIndicator(
      onRefresh: () async {
        reload();
        await data.then<void>((_) {}, onError: (_) {});
      },
      child: Body(
        children: [
          if (notice != null) ...[Notice(notice!), gap],
          PlanHero(
            'Свободно на счетах',
            sum((a) => a.available),
            'Закреплено за целями и подушкой\n${rub(sum((a) => a.reserved))}',
          ),
          gap,
          card(reserve),
          Row(
            children: [
              const Expanded(child: Text('Мои цели', style: section)),
              TextButton.icon(
                onPressed: () async {
                  final result = await openPage<ReviewResult>(
                    context,
                    GoalEditor(widget.api, widget.calendar, accounts),
                  );
                  if (result != null) reload(result);
                },
                icon: const Icon(Icons.add),
                label: const Text('Новая цель'),
              ),
            ],
          ),
          smallGap,
          if (active.isEmpty)
            const Panel(
              children: [
                Text('На что хотите накопить?', style: section),
                smallGap,
                Text(
                  'Укажите сумму и дату. План покажет, сколько откладывать каждый месяц.',
                  style: hint,
                ),
              ],
            ),
          for (final g in active) card(g),
          if (past.isNotEmpty)
            ExpansionTile(
              title: const Text('Завершённые и архив'),
              children: past.map(card).toList(),
            ),
        ],
      ),
    );
  });
}
