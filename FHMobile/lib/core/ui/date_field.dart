import 'package:material_ui/material_ui.dart';

import 'money.dart';

class DateField extends StatelessWidget {
  const DateField(
    this.date,
    this.onChange, {
    required this.today,
    this.first,
    this.last,
    super.key,
  });
  final DateTime date;
  final DateTime? first, last;
  final DateTime today;
  final ValueChanged<DateTime> onChange;

  @override
  Widget build(BuildContext context) => InkWell(
    borderRadius: BorderRadius.circular(14),
    onTap: () async {
      final selected = await showDatePicker(
        context: context,
        initialDate: first != null && date.isBefore(first!)
            ? first
            : date.isAfter(last ?? today)
            ? last ?? today
            : date,
        firstDate: first ?? DateTime(1900),
        lastDate: last ?? today,
        currentDate: today,
      );
      if (context.mounted && selected != null) onChange(selected);
    },
    child: InputDecorator(
      decoration: const InputDecoration(
        suffixIcon: Icon(Icons.calendar_today_outlined, size: 20),
      ),
      child: Text(localDay(date), style: const TextStyle(fontSize: 16)),
    ),
  );
}
