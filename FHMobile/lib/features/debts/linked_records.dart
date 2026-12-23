import 'package:material_ui/material_ui.dart';

import '../../core/business_calendar.dart';
import '../../core/network/api.dart';
import '../../core/network/debt_models.dart';
import 'debt_records.dart';
import '../../core/network/errors.dart';
import '../../core/ui/style.dart';

class LinkedRecords extends StatefulWidget {
  const LinkedRecords(
    this.api,
    this.calendar,
    this.debtId,
    this.factId, {
    super.key,
  });
  final FinanceApi api;
  final BusinessCalendar calendar;
  final String debtId, factId;

  @override
  State<LinkedRecords> createState() => _LinkedRecordsState();
}

class _LinkedRecordsState extends State<LinkedRecords> {
  late Future<Debt> data = widget.api.debt(widget.debtId);
  @override
  Widget build(BuildContext context) => FutureBuilder<Debt>(
    future: data,
    builder: (_, snapshot) {
      if (snapshot.hasData) {
        return RecordsScreen(
          widget.api,
          snapshot.requireData,
          calendar: widget.calendar,
          focusId: widget.factId,
        );
      }
      return Scaffold(
        appBar: AppBar(title: const Text('История долга')),
        body: Body(
          children: [
            if (snapshot.hasError)
              Notice(
                (snapshot.error as ApiError).message,
                retry: () =>
                    setState(() => data = widget.api.debt(widget.debtId)),
              )
            else
              const LinearProgressIndicator(),
          ],
        ),
      );
    },
  );
}
