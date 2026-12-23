import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/calendar_models.dart';
import '../../core/ui/money.dart';
import '../calendar/calendar_ui.dart';
import 'debt_due.dart';
import 'debts_screen.dart';

class UndatedNote extends StatefulWidget {
  const UndatedNote(
    this.api,
    this.calendar,
    this.month,
    this.onReturn, {
    this.events,
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final DateTime month;
  final List<Occurrence>? events;
  final VoidCallback onReturn;

  @override
  State<UndatedNote> createState() => _UndatedNoteState();
}

class _UndatedNoteState extends State<UndatedNote> {
  late final data = load();

  Future<String?> load() async {
    final month = widget.month;
    final period = isoDay(month).substring(0, 7);
    final summary = await widget.api.debtDashboard(period);
    final String unpaid = summary['unpaid'];
    final unknown = summary['unknown_minimum'] == true;
    final warning = unknown ? 'Часть минимумов неизвестна.' : '';
    if (unpaid == '0.00') return unknown ? warning : null;
    final events =
        widget.events ??
        await widget.api.occurrences(
          '$period-01',
          isoDay(DateTime(month.year, month.month + 1, 0)),
          filters: const CalendarFilters(kind: 'DEBT'),
        );
    final scheduled = events
        .where((e) => e.kind == 'DEBT' && e.pending)
        .fold(BigInt.zero, (amount, e) => amount + kopecks(e.remaining));
    final left = undatedDebt(unpaid, scheduled);
    if (left == null) return 'Суммы изменились. Обновите сводку долгов.';
    if (left == BigInt.zero) return unknown ? warning : null;
    return [
      '${humanDate(month, monthOnly: true)} · ещё ${rub(fromKopecks(left))} по долгам без даты.',
      'Эти минимумы не входят в календарь.',
      if (unknown) warning,
    ].join(' ');
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: data,
    builder: (context, snapshot) {
      final message = snapshot.hasError
          ? 'Не удалось проверить минимумы без даты. Сверьте долги.'
          : snapshot.data;
      if (message == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(message, style: const TextStyle(color: amberInk)),
            TextButton.icon(
              onPressed: () async {
                await Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => DebtsScreen(
                      widget.api,
                      widget.calendar,
                      initialMonth: widget.month,
                    ),
                  ),
                );
                if (mounted) widget.onReturn();
              },
              icon: const Icon(Icons.calendar_month_outlined),
              label: const Text('Проверить графики долгов'),
            ),
          ],
        ),
      );
    },
  );
}
