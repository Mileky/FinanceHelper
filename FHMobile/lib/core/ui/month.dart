import 'package:intl/intl.dart';

String monthName(String month) {
  final name = DateFormat(
    'LLLL yyyy',
    'ru',
  ).format(DateTime.parse('$month-01'));
  return name[0].toUpperCase() + name.substring(1);
}
