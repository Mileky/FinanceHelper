import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/calendar_models.dart';
import '../../core/network/errors.dart';
import '../../core/network/models.dart';
import '../../core/ui/command.dart';
import '../../core/ui/money.dart';
import '../../core/ui/style.dart';
import '../debts/undated_note.dart';
import 'calendar_filters.dart';
import 'calendar_ui.dart';
import 'month_grid.dart';
import 'occurrence_screen.dart';
import 'recurrences_screen.dart';
import 'rule_editor.dart';

class CalendarGlance extends StatefulWidget {
  const CalendarGlance(this.api, this.today, this.open, {super.key});
  final FinanceApi api;
  final DateTime today;
  final ValueChanged<DateTime> open;
  @override
  State<CalendarGlance> createState() => _CalendarGlanceState();
}

class _CalendarGlanceState extends State<CalendarGlance> {
  late final upcoming = widget.api.occurrences(
    isoDay(nextDay(widget.today, -30)),
    isoDay(nextDay(widget.today, 13)),
  );
  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: upcoming,
    builder: (context, snapshot) {
      final pending = snapshot.data?.where((e) => e.pending);
      final lateItem = pending?.where((e) => e.status == 'OVERDUE').lastOrNull;
      final item = lateItem ?? pending?.firstOrNull;
      return Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        child: ListTile(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 18,
            vertical: 6,
          ),
          onTap: () => widget.open(item?.due ?? widget.today),
          title: const Row(
            children: [
              Icon(Icons.calendar_month_rounded, color: pine),
              SizedBox(width: 10),
              Expanded(child: Text('Календарь', style: section)),
            ],
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              item != null
                  ? '${lateItem == null ? '' : 'Просрочено · '}${localDay(item.due)} · ${item.name}\n${remainingLabel(item)} ${rub(item.remaining)}'
                  : snapshot.hasError
                  ? 'Откройте календарь, чтобы обновить события'
                  : snapshot.hasData
                  ? 'На ближайшие 14 дней нет событий с датой'
                  : 'Загружаем события…',
              style: TextStyle(color: lateItem == null ? muted : danger),
            ),
          ),
          trailing: const Icon(Icons.chevron_right_rounded, color: muted),
        ),
      );
    },
  );
}

class CalendarScreen extends StatefulWidget {
  const CalendarScreen(this.api, this.calendar, {this.initialDate, super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  final DateTime? initialDate;
  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen> {
  DateTime get today => widget.calendar.today;
  CalendarRange month(DateTime d, CalendarFilters filters) => (
    from: DateTime(d.year, d.month),
    to: DateTime(d.year, d.month + 1, 0),
    filters: filters,
  );
  late CalendarRange range = month(
    widget.initialDate ?? today,
    const CalendarFilters(),
  );
  late Future<List<Occurrence>> data = load();
  int? selected;
  bool get fullMonth =>
      range.from.day == 1 &&
      range.to == DateTime(range.from.year, range.from.month + 1, 0);
  Future<List<Occurrence>> load() => widget.api.occurrences(
    isoDay(range.from),
    isoDay(range.to),
    filters: range.filters,
  );
  void reload([CalendarRange? period]) => setState(() {
    if (period != null) {
      range = period;
      selected = null;
    }
    data = load();
  });

  Future<void> filters() async {
    final result = await Navigator.push<CalendarRange>(
      context,
      MaterialPageRoute(
        builder: (_) => CalendarFilterScreen(widget.api, range, today),
      ),
    );
    if (mounted && result != null) reload(result);
  }

  bool adding = false;
  DateTime get selectedDate =>
      DateTime(range.from.year, range.from.month, selected!);
  Future<void> addEvent() async {
    if (adding) return;
    final date = selectedDate;
    setState(() => adding = true);
    try {
      final catalog = await widget.api.calendarCatalog();
      if (!mounted) return;
      final result = await Navigator.push<ReviewResult>(
        context,
        MaterialPageRoute(
          builder: (_) => RuleEditor(
            widget.api,
            widget.calendar,
            catalog,
            singleDate: date,
          ),
        ),
      );
      if (!mounted || result == null) return;
      final message = reviewNotice(result);
      if (message != null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
      reload(month(date, const CalendarFilters()));
    } on ApiError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => adding = false);
    }
  }

  Future<void> templates() async {
    final result = await Navigator.push<Recurrence>(
      context,
      MaterialPageRoute(
        builder: (_) => RecurrencesScreen(widget.api, widget.calendar),
      ),
    );
    if (!mounted) return;
    if (result == null) {
      reload();
      return;
    }
    final start = result.start.isAfter(today)
        ? result.start
        : result.end?.isBefore(today) == true
        ? result.end!
        : today;
    reload(
      month(start, CalendarFilters(rule: (id: result.id, name: result.name))),
    );
  }

  Future<void> openEvent(Occurrence event) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => OccurrenceScreen(widget.api, widget.calendar, event.id),
      ),
    );
    if (mounted) reload();
  }

  List<String> get active {
    final f = range.filters;
    return [
      ?sources[f.kind],
      ?states[f.status],
      if (f.direction != null) operationLabel(f.direction!),
      ?f.account?.name,
      ?f.rule?.name,
      ?f.debt?.name,
      ?f.goal?.name,
    ];
  }

  Widget periodHeader() {
    final d = range.from;
    if (!fullMonth) {
      return TextButton.icon(
        onPressed: filters,
        icon: const Icon(Icons.date_range_rounded),
        label: Text('${localDay(d)} — ${localDay(range.to)}', style: section),
      );
    }
    return Row(
      children: [
        IconButton(
          tooltip: 'Предыдущий месяц',
          onPressed: d.year == 1 && d.month == 1
              ? null
              : () =>
                    reload(month(DateTime(d.year, d.month - 1), range.filters)),
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        Expanded(
          child: TextButton(
            onPressed: filters,
            child: Text(
              humanDate(d, monthOnly: true),
              style: section,
              textAlign: TextAlign.center,
            ),
          ),
        ),
        IconButton(
          tooltip: 'Следующий месяц',
          onPressed: d.year == 9999 && d.month == 12
              ? null
              : () =>
                    reload(month(DateTime(d.year, d.month + 1), range.filters)),
          icon: const Icon(Icons.chevron_right_rounded),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Календарь'),
      actions: [
        IconButton(
          tooltip: 'Текущий месяц',
          onPressed: () => reload(month(today, range.filters)),
          icon: const Icon(Icons.today_outlined),
        ),
        IconButton(
          tooltip: 'Обновить',
          onPressed: reload,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: Body(
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 6,
          children: [
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 44),
                padding: const EdgeInsets.symmetric(horizontal: 14),
              ),
              onPressed: templates,
              icon: const Icon(Icons.repeat_rounded, size: 19),
              label: const Text('Шаблоны'),
            ),
            TextButton.icon(
              onPressed: filters,
              icon: const Icon(Icons.tune_rounded),
              label: const Text('Фильтры'),
            ),
          ],
        ),
        if (active.isNotEmpty || !fullMonth)
          Row(
            children: [
              Expanded(
                child: Text(
                  active.join(' · '),
                  style: const TextStyle(
                    color: pine,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextButton(
                onPressed: () =>
                    reload(month(range.from, const CalendarFilters())),
                child: const Text('Сбросить'),
              ),
            ],
          ),
        periodHeader(),
        const SizedBox(height: 6),
        FutureBuilder(
          future: data,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const LinearProgressIndicator();
            }
            if (snapshot.hasError) {
              return Notice(
                (snapshot.error as ApiError).message,
                retry: reload,
              );
            }
            final all = snapshot.requireData;
            final groups = <DateTime, List<Occurrence>>{};
            for (final e in all) {
              if (selected == null || e.due.day == selected) {
                (groups[e.due] ??= []).add(e);
              }
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (fullMonth && active.isEmpty && selected == null)
                  UndatedNote(
                    widget.api,
                    widget.calendar,
                    range.from,
                    reload,
                    events: all,
                    key: ObjectKey(all),
                  ),
                if (fullMonth)
                  MonthGrid(
                    range.from,
                    today,
                    all,
                    selected,
                    (v) => setState(() => selected = v),
                  ),
                if (selected != null) ...[
                  const SizedBox(height: 12),
                  Primary(
                    'Добавить на ${localDay(selectedDate)}',
                    addEvent,
                    busy: adding,
                    icon: Icons.add,
                  ),
                  TextButton(
                    onPressed: () => setState(() => selected = null),
                    child: const Text('Все события месяца'),
                  ),
                ],
                if (groups.isEmpty) ...[
                  const SizedBox(height: 24),
                  Text(
                    selected == null
                        ? 'За этот период событий с датой нет'
                        : 'На эту дату событий нет',
                    style: section,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    active.isEmpty
                        ? 'Создайте шаблон регулярного платежа или дохода. План не меняет остаток счёта.'
                        : 'Измените фильтры или период.',
                    style: const TextStyle(color: muted),
                  ),
                  if (active.isEmpty && selected == null)
                    TextButton.icon(
                      onPressed: templates,
                      icon: const Icon(Icons.add),
                      label: const Text('Открыть шаблоны'),
                    ),
                ],
                for (final group in groups.entries) ...[
                  const SizedBox(height: 20),
                  Text(
                    humanDate(
                      group.key,
                      withYear: range.from.year != range.to.year,
                    ),
                    style: section,
                  ),
                  for (final e in group.value) ...[
                    const SizedBox(height: 10),
                    EventTile(e, () => openEvent(e)),
                  ],
                ],
              ],
            );
          },
        ),
      ],
    ),
  );
}
