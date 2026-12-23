import 'package:material_ui/material_ui.dart';

import '../../core/network/calendar_models.dart';
import '../calendar/calendar_ui.dart' show EventTile, nextDay;
import '../calendar/occurrence_screen.dart';
import '../debts/undated_note.dart';
import 'analytics_ui.dart';

class UpcomingReport extends StatefulWidget {
  const UpcomingReport(this.api, this.calendar, {super.key});
  final FinanceApi api;
  final BusinessCalendar calendar;
  @override
  State<UpcomingReport> createState() => _UpcomingReportState();
}

class _UpcomingReportState extends State<UpcomingReport> {
  int days = 30;
  late final today = widget.calendar.today;
  DateTime get last => nextDay(today, days - 1);
  Future<List<Occurrence>>? data;
  Future<List<Occurrence>> load() async {
    final items = await widget.api.occurrences(isoDay(today), isoDay(last));
    return items.where((o) => o.pending).toList();
  }

  void refresh([int? span]) => setState(() {
    days = span ?? days;
    data = null;
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Предстоящие события')),
    body: Body(
      children: [
        const Text('По календарю · Все счета', style: section),
        smallGap,
        Text('${localDay(today)} — ${localDay(last)}', style: hint),
        Wrap(
          spacing: 8,
          children: [
            for (final n in [7, 30, 90])
              ChoiceChip(
                label: Text('$n дней'),
                selected: n == days,
                showCheckmark: false,
                onSelected: (_) => refresh(n),
              ),
          ],
        ),
        gap,
        FutureBuilder(
          future: data ??= load(),
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const LinearProgressIndicator();
            }
            if (snapshot.hasError) {
              return Notice(
                (snapshot.error as ApiError).message,
                retry: refresh,
              );
            }
            final items = snapshot.requireData;
            BigInt sum(bool Function(Occurrence) include) => items
                .where(include)
                .fold(BigInt.zero, (v, e) => v + kopecks(e.remaining));
            bool cash(Occurrence e) =>
                e.kind == 'RECURRING' || e.kind == 'DEBT';
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Panel(
                  children: [
                    Metric(
                      'Ожидаемые поступления',
                      rubFromKopecks(sum((e) => cash(e) && e.income)),
                      color: pine,
                    ),
                    Metric(
                      'Предстоящие выплаты',
                      rubFromKopecks(sum((e) => cash(e) && !e.income)),
                      color: orangeInk,
                    ),
                    Metric(
                      'По долгам с датой',
                      rubFromKopecks(sum((e) => e.kind == 'DEBT' && !e.income)),
                    ),
                    Metric(
                      'Отдельно на цели и подушку',
                      rubFromKopecks(
                        sum((e) => e.kind == 'GOAL' || e.kind == 'SAVINGS'),
                      ),
                    ),
                    smallGap,
                    const Text(
                      'Здесь только события с датой. Расчётные минимумы без графика в выплаты за период не входят.',
                      style: detail,
                    ),
                  ],
                ),
                gap,
                UndatedNote(
                  widget.api,
                  widget.calendar,
                  today,
                  refresh,
                  key: ObjectKey(items),
                ),
                if (items.isEmpty)
                  const Text(
                    'Нет предстоящих событий за этот период.',
                    style: hint,
                  ),
                for (final item in items) ...[
                  Text(localDay(item.due), style: bold),
                  smallGap,
                  EventTile(item, () async {
                    await openPage<void>(
                      context,
                      OccurrenceScreen(widget.api, widget.calendar, item.id),
                    );
                    if (mounted) refresh();
                  }),
                  gap,
                ],
              ],
            );
          },
        ),
      ],
    ),
  );
}
