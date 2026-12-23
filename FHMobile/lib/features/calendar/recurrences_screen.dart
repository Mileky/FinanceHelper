import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/calendar_models.dart';
import '../../core/network/errors.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import 'calendar_ui.dart';
import 'rule_editor.dart';

typedef _Templates = ({List<Recurrence> rules, CalendarCatalog catalog});

class RecurrencesScreen extends StatefulWidget {
  const RecurrencesScreen(this.api, this.calendar, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  @override
  State<RecurrencesScreen> createState() => _RecurrencesScreenState();
}

class _RecurrencesScreenState extends State<RecurrencesScreen> {
  late Future<_Templates> data = load();
  Future<_Templates> load() async => (
    rules: await widget.api.recurrences(),
    catalog: await widget.api.calendarCatalog(),
  );
  String? notice;
  void reload([ReviewResult? result]) => setState(() {
    notice = reviewNotice(result);
    data = load();
  });
  Future<void> edit(CalendarCatalog catalog, [Recurrence? rule]) async {
    final result = await Navigator.push<ReviewResult>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            RuleEditor(widget.api, widget.calendar, catalog, rule: rule),
      ),
    );
    if (mounted && result != null) reload(result);
  }

  Future<void> change(Recurrence rule, RuleAction action) async {
    final today = BusinessCalendar(rule.zone).today;
    final first = action == RuleAction.resume && rule.effective.isAfter(today)
        ? rule.effective
        : today;
    final (label, effect) = switch (action) {
      RuleAction.pause => (
        'Приостановить',
        'Новые события перестанут появляться до возобновления.',
      ),
      RuleAction.resume => (
        'Возобновить',
        'События снова появятся по прежнему расписанию.',
      ),
      RuleAction.cancel => (
        'Отменить шаблон',
        'Неоплаченные события будут отменены. Возобновить шаблон будет нельзя.',
      ),
    };
    final date = await showDatePicker(
      context: context,
      initialDate: first,
      firstDate: first,
      currentDate: today,
      lastDate: yearAhead(today),
      helpText: '$label с даты · ${rule.zone}',
    );
    if (!mounted || date == null) return;
    final result = await review(
      context,
      '$label?',
      [
        rule.name,
        'С ${localDay(date)} · ${rule.zone}',
        effect,
        'Оплаченные, частично оплаченные и пропущенные события сохранятся.',
      ].join('\n'),
      label,
      (key, _) async {
        await widget.api.changeRecurrence(rule, action, isoDay(date), key);
      },
      destructive: action == RuleAction.cancel,
    );
    if (mounted && result != ReviewResult.cancelled) reload(result);
  }

  Widget card(Recurrence rule, CalendarCatalog catalog) {
    final active = rule.status == 'ACTIVE', paused = rule.status == 'PAUSED';
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          key: ValueKey((rule.id, rule.revision)),
          shape: const Border(),
          collapsedShape: const Border(),
          title: Text(rule.name, style: section),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 6),
              Text(
                '${operationLabel(rule.direction)} · ${rule.estimated ? 'около ' : ''}${rub(rule.amount)}',
              ),
              Text(
                rule.start == rule.end
                    ? 'Однократно'
                    : cadence(rule.frequency, rule.interval),
                style: const TextStyle(color: muted),
              ),
              const SizedBox(height: 8),
              StateLabel(
                '${ruleStates[rule.status]} с ${localDay(rule.effective)}',
                active
                    ? pine
                    : paused
                    ? amberInk
                    : muted,
              ),
            ],
          ),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Divider(),
            Text(
              '${catalog.accounts[rule.accountId]?.name ?? 'Счёт недоступен'} · ${catalog.categories[rule.categoryId]?.name ?? 'Категория недоступна'}',
            ),
            Text(
              rule.start == rule.end
                  ? '${localDay(rule.start)} · ${rule.zone}'
                  : 'С ${localDay(rule.start)}${rule.end == null ? '' : ' по ${localDay(rule.end!)}'} · ${rule.zone}',
            ),
            TextButton.icon(
              onPressed: () => Navigator.pop(context, rule),
              icon: const Icon(Icons.calendar_month_rounded),
              label: const Text('В календарь'),
            ),
            if (active) ...[
              OutlinedButton(
                onPressed: () => edit(catalog, rule),
                child: const Text('Изменить'),
              ),
              TextButton(
                onPressed: () => change(rule, RuleAction.pause),
                child: const Text('Приостановить'),
              ),
            ],
            if (paused)
              OutlinedButton(
                onPressed: () => change(rule, RuleAction.resume),
                child: const Text('Возобновить'),
              ),
            if (active || paused)
              TextButton(
                onPressed: () => change(rule, RuleAction.cancel),
                child: const Text(
                  'Отменить шаблон',
                  style: TextStyle(color: danger),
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
      title: const Text('Шаблоны'),
      actions: [
        IconButton(
          tooltip: 'Обновить',
          onPressed: reload,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: FutureBuilder(
      future: data,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Body(
            children: [
              Notice((snapshot.error as ApiError).message, retry: reload),
            ],
          );
        }
        final list = snapshot.requireData;
        return Body(
          children: [
            const Text('Регулярные платежи и доходы', style: section),
            const SizedBox(height: 8),
            const Text(
              'План не меняет баланс. Подтвердите оплату в календаре или выберите операцию из истории.',
              style: TextStyle(color: muted),
            ),
            const SizedBox(height: 18),
            Primary('Новый шаблон', () => edit(list.catalog), icon: Icons.add),
            if (notice != null) Notice(notice!),
            if (list.rules.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 24),
                child: Text(
                  'Пока нет шаблонов. Для разового события выберите периодичность «Однократно».',
                ),
              ),
            for (final rule in list.rules) card(rule, list.catalog),
          ],
        );
      },
    ),
  );
}
