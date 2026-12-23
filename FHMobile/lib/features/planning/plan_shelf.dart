import 'package:material_ui/material_ui.dart';

import 'plan_editor.dart';
import 'plan_reports.dart';
import 'plan_screen.dart';
import 'planning_ui.dart';

class PlanShelf extends StatefulWidget {
  const PlanShelf(this.api, this.calendar, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  @override
  State<PlanShelf> createState() => _PlanShelfState();
}

class _PlanShelfState extends State<PlanShelf> {
  late var data = load();
  Future<List<PlanVersion>> load() async => [
    ...await widget.api.versions(),
    ...await widget.api.versions(scenarios: true),
  ];
  void reload() {
    if (mounted) {
      setState(() {
        data = load();
      });
    }
  }

  Future<void> start() async {
    final v = await openPage<PlanVersion>(
      context,
      PlanEditor(widget.api, widget.calendar),
    );
    if (v != null && mounted) {
      await show(v);
    } else {
      reload();
    }
  }

  Future<void> show(PlanVersion plan) async {
    await openPage<void>(
      context,
      PlanScreen(widget.api, widget.calendar, plan),
    );
    reload();
  }

  Future<void> compare(List<PlanVersion> all) async {
    String label(PlanVersion v) =>
        '${v.name} · ${versionLabel(v)}\n${stamp(v, widget.calendar)}';
    final a = await chooseValue(context, 'Исходный вариант', {
      for (final v in all) v.id!: label(v),
    });
    if (!mounted || a == null) return;
    final b = await chooseValue(context, 'С чем сравнить', {
      for (final v in all)
        if (v.id != a) v.id!: label(v),
    });
    if (!mounted || b == null) return;
    await openPage<void>(
      context,
      PlanReport(
        widget.api,
        all.firstWhere((v) => v.id == a),
        other: all.firstWhere((v) => v.id == b),
      ),
    );
  }

  Widget tile(PlanVersion v) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 10),
    title: Text(v.name),
    subtitle: Text(
      '${versionLabel(v)} · ${stamp(v, widget.calendar)}${v.stale ? ' · Устарел' : ''}',
    ),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: () => show(v),
  );
  @override
  Widget build(BuildContext context) => LoadedBody(data, reload, (all) {
    final current = all.where((v) => v.approved).firstOrNull;
    final peak = current?.peakDeficitMonth;
    final proposals = all.where((v) => v.canApprove);
    final drafts = all.where((v) => v.status == 'DRAFT' && !v.stale);
    final scenarios = all.where((v) => v.status == 'SCENARIO');
    final past = all.where(
      (v) => v.status == 'SUPERSEDED' || v.status == 'CANCELLED' || v.stale,
    );
    return Body(
      children: [
        if (current == null) ...[
          const Panel(
            children: [
              Text('Персональный план', style: section),
              gap,
              Text(
                'Посмотрите, сколько останется после обязательных платежей и сколько можно направить на накопления. Для начала хватит одного счёта.',
              ),
            ],
          ),
          gap,
        ] else ...[
          InkWell(
            onTap: () => show(current),
            child: PlanHero(
              'Действует V${current.revision} · ${current.name}',
              peak == null ? current.closing : current.deficit,
              [
                if (peak == null)
                  'Свободно к концу периода'
                else ...[
                  'Пик дефицита · ${monthName(peak["month"])}',
                  'Итог периода · ${rub(current.closing)}',
                ],
                stamp(current, widget.calendar),
              ].join('\n'),
              alert: peak != null,
            ),
          ),
          Row(
            children: [
              Expanded(
                child: TextButton(
                  onPressed: () => show(current),
                  child: const Text('Открыть план'),
                ),
              ),
              Expanded(
                child: TextButton(
                  onPressed: () =>
                      openPage<void>(context, PlanReport(widget.api, current)),
                  child: const Text('План и факт'),
                ),
              ),
            ],
          ),
          smallGap,
        ],
        Primary('Новый расчёт', start, icon: Icons.add),
        if (all.length >= 2)
          TextButton.icon(
            onPressed: () => compare(all),
            icon: const Icon(Icons.compare_arrows_rounded),
            label: const Text('Сравнить варианты'),
          ),
        if (proposals.isNotEmpty) ...[
          gap,
          const Text('На утверждение', style: section),
          smallGap,
          const Text(
            'Выберите предложение и проверьте суммы перед утверждением.',
            style: hint,
          ),
          smallGap,
          for (final v in proposals)
            Material(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              child: tile(v),
            ),
        ],
        if (drafts.isNotEmpty) ...[
          gap,
          const Text('Черновики', style: section),
          for (final v in drafts) tile(v),
        ],
        if (scenarios.isNotEmpty) ...[
          gap,
          const Text('Сценарии', style: section),
          for (final v in scenarios) tile(v),
        ],
        if (past.isNotEmpty) ...[
          gap,
          ExpansionTile(
            title: const Text('История версий'),
            children: past.map(tile).toList(),
          ),
        ],
      ],
    );
  });
}
