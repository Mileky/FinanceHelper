import 'package:material_ui/material_ui.dart';

import '../../core/ui/paged_list.dart';
import 'fund_editor.dart';
import 'goal_funding.dart';
import 'plan_shelf.dart';
import 'planning_ui.dart';

class FundScreen extends StatefulWidget {
  const FundScreen(
    this.api,
    this.calendar, {
    this.goalId,
    this.allocationId,
    this.planned,
    this.onChanged,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final String? goalId, planned, allocationId;
  final VoidCallback? onChanged;
  @override
  State<FundScreen> createState() => _FundScreenState();
}

class _FundScreenState extends State<FundScreen> {
  late var data = load();
  String? notice;
  bool changed = false;
  Future<(Fund, List<Account>)> load() async {
    final id = widget.goalId;
    return (
      id == null ? await widget.api.reserve() : await widget.api.goal(id),
      await widget.api.accountChoices(),
    );
  }

  void reload([ReviewResult? result]) {
    if (!mounted || result == ReviewResult.cancelled) return;
    if (result != null) {
      changed = true;
      widget.onChanged?.call();
    }
    setState(() {
      notice = reviewNotice(result);
      data = load();
    });
  }

  Future<void> edit(Widget editor) async {
    final result = await openPage<ReviewResult>(context, editor);
    if (result != null) reload(result);
  }

  Future<void> status(Goal g, String status) async {
    final archive = status == 'ARCHIVED';
    final action = archive
        ? 'В архив'
        : status == 'ACTIVE'
        ? 'Возобновить'
        : 'Завершить';
    reload(
      await review(
        context,
        '$action · ${g.name}?',
        archive
            ? 'Освободится ${rub(g.allocated)}. История сохранится, редактирование будет закрыто.'
            : 'Сохранится закрепление ${rub(g.allocated)}. Баланс счетов не изменится.',
        action,
        (key, _) async {
          await widget.api.updateGoal(g, {
            'status': status,
            if (archive) 'release_allocations': true,
          }, key);
        },
        destructive: archive,
      ),
    );
  }

  Future<void> disable(Reserve r) async {
    reload(
      await review(
        context,
        'Отключить подушку?',
        'Все ${rub(r.allocated)} снова будут свободны. Баланс счетов останется прежним. Для изменения плана потребуется новый расчёт.',
        'Отключить и освободить',
        (key, _) async {
          await widget.api.configureReserve(r, {
            'enabled': false,
            'release_allocations': true,
          }, key);
        },
        destructive: true,
      ),
    );
  }

  void history(FundAllocation a, String name) {
    openPage<void>(
      context,
      Scaffold(
        appBar: AppBar(title: const Text('История закрепления')),
        body: Body(
          children: [
            Text(name, style: section),
            gap,
            PagedList<Json>(
              fetch: (cursor) => widget.api.fundHistory(a.id, cursor),
              empty: const Text('Нет изменений'),
              item: (j) => ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('${money(j, 'before')} → ${money(j, 'after')}'),
                subtitle: Text(
                  '${localDay(widget.calendar.dayAt(DateTime.parse(j['changed_at'])))} · ${j['reason'] == 'REDUCED' ? 'Уменьшено при списании' : 'Изменение вручную'}',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      actions: [
        IconButton(
          tooltip: 'Обновить',
          onPressed: () => reload(),
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
      title: Text(
        widget.goalId == null ? 'Подушка безопасности' : 'Финансовая цель',
      ),
    ),
    body: LoadedBody(data, reload, (pair) {
      final (f, accounts) = pair;
      final canChange = f.active;
      final planned = changed ? null : widget.planned;
      final visible = accounts
          .where(
            (a) => f.forAccount(a.id) != null || (!a.archived && canChange),
          )
          .toList();
      final linked = widget.allocationId;
      final index = linked == null
          ? -1
          : visible.indexWhere((a) => f.forAccount(a.id)?.id == linked);
      if (index > 0) visible.insert(0, visible.removeAt(index));
      return Body(
        children: [
          if (linked != null && index < 0 && !changed) ...[
            const Notice('Запрошенное закрепление больше недоступно.'),
            gap,
          ],
          if (notice != null) ...[Notice(notice!), gap],
          if (f is Goal) ...[
            Panel(
              children: [
                Text(f.name, style: title),
                gap,
                TargetProgress(f),
                const Divider(height: 24),
                Metric(
                  'Срок',
                  localDay(f.date),
                  color: f.overdue ? danger : ink,
                ),
                Metric('Приоритет', '${f.priority}'),
                if (f.active)
                  Metric('Нужно в месяц', rub(f.monthly), color: pine)
                else
                  Metric('Статус', f.archived ? 'В архиве' : 'Достигнута'),
                if (f.overdue && f.active)
                  const Text(
                    'Срок прошёл. Измените дату или сумму цели.',
                    style: TextStyle(color: danger),
                  ),
                if (f.active)
                  TextButton.icon(
                    onPressed: () => edit(
                      GoalEditor(
                        widget.api,
                        widget.calendar,
                        accounts,
                        goal: f,
                      ),
                    ),
                    icon: const Icon(Icons.edit_outlined),
                    label: const Text('Изменить цель'),
                  ),
              ],
            ),
            gap,
          ] else if (f is Reserve) ...[
            if (f.active) ...[
              PlanHero(
                'Накоплено',
                f.allocated,
                f.coverage == null
                    ? 'Нет данных о необходимых расходах'
                    : 'Хватит на ${amountText(f.coverage)} мес. необходимых расходов',
              ),
              gap,
              Panel(
                children: [
                  Text(
                    f.custom == null
                        ? 'Запас на ${f.months} мес.'
                        : 'Своя сумма',
                    style: section,
                  ),
                  gap,
                  TargetProgress(f),
                  const Divider(height: 22),
                  Metric('Расходы в месяц', rub(f.essential)),
                  Text(
                    f.manual ? 'Заданы вручную' : 'Среднее за три полных месяца с обязательными платежами по долгам',
                    style: hint,
                  ),
                  if (f.freeCoverage != null)
                    Metric(
                      'Свободные деньги',
                      '${amountText(f.freeCoverage)} мес.',
                    ),
                  Metric('Приоритет', '${f.priority}'),
                  smallGap,
                  const Text(
                    'План подбирает посильный взнос с учётом обязательств и других целей.',
                    style: hint,
                  ),
                  TextButton.icon(
                    onPressed: () => edit(ReserveEditor(widget.api, f)),
                    icon: const Icon(Icons.tune),
                    label: const Text('Настроить подушку'),
                  ),
                ],
              ),
              gap,
            ] else ...[
              const Panel(
                children: [
                  Text('Подушка отключена', style: section),
                  gap,
                  Text(
                    'Можно отложить деньги на 3–6 месяцев необходимых расходов или задать свою сумму. Пока подушка отключена, план не предусматривает взносов в неё.',
                  ),
                ],
              ),
              gap,
              Primary(
                'Настроить подушку',
                () => edit(ReserveEditor(widget.api, f)),
              ),
              gap,
            ],
          ],
          if (f is Goal && !f.archived)
            GoalFunding(
              widget.api,
              widget.calendar,
              f,
              accounts,
              reload,
              key: ObjectKey(data),
            ),
          if (planned != null && canChange && f is Reserve) ...[
            Notice(
              'По календарю осталось внести ${rub(planned)}. Выберите счёт и проверьте сумму.',
              error: false,
            ),
            gap,
          ],
          if (visible.isNotEmpty || canChange) ...[
            Text(
              canChange ? 'Деньги на счетах' : 'История по счетам',
              style: section,
            ),
            smallGap,
            if (canChange)
              const Text(
                'Нажмите на счёт, чтобы закрепить или освободить деньги. Баланс не изменится.',
                style: hint,
              ),
            gap,
            if (visible.isEmpty)
              const Text('Сначала создайте счёт на главном экране.'),
            for (final a in visible) ...[
              Builder(
                builder: (_) {
                  final allocation = f.forAccount(a.id);
                  final enabled =
                      canChange &&
                      !a.archived &&
                      (kopecks(a.available) > BigInt.zero ||
                          allocation != null && allocation.amount != '0.00');
                  return Panel(
                    color: linked != null && allocation?.id == linked
                        ? mist
                        : Colors.white,
                    children: [
                      InkWell(
                        onTap: enabled
                            ? () => edit(
                                AllocationEditor(
                                  widget.api,
                                  f,
                                  a,
                                  planned: planned,
                                ),
                              )
                            : null,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Expanded(child: Text(a.name, style: section)),
                                if (enabled)
                                  const Icon(
                                    Icons.chevron_right_rounded,
                                    color: pine,
                                  ),
                              ],
                            ),
                            if (!a.archived)
                              Metric('Свободно', rub(a.available)),
                            Metric(
                              'Закреплено',
                              rub(allocation?.amount ?? '0.00'),
                              color: pine,
                            ),
                          ],
                        ),
                      ),
                      if (allocation != null)
                        TextButton(
                          onPressed: () => history(allocation, a.name),
                          child: const Text('История закрепления'),
                        ),
                    ],
                  );
                },
              ),
              gap,
            ],
          ],
          if (canChange)
            OutlinedButton.icon(
              onPressed: () async {
                await openPage<void>(
                  context,
                  Scaffold(
                    appBar: AppBar(title: const Text('Финансовый план')),
                    body: PlanShelf(widget.api, widget.calendar),
                  ),
                );
                if (mounted) reload();
              },
              icon: const Icon(Icons.insights),
              label: const Text('Посмотреть план взносов'),
            ),
          if (f is Goal && !f.archived) ...[
            if (f.active && f.missing == '0.00')
              Primary('Цель достигнута', () => status(f, 'ACHIEVED')),
            if (!f.active)
              Primary('Возобновить накопление', () => status(f, 'ACTIVE')),
            TextButton(
              onPressed: () => status(f, 'ARCHIVED'),
              child: const Text('Перенести в архив'),
            ),
          ],
          if (f is Reserve && f.active)
            TextButton(
              onPressed: () => disable(f),
              child: const Text(
                'Отключить подушку',
                style: TextStyle(color: danger),
              ),
            ),
        ],
      );
    }),
  );
}
