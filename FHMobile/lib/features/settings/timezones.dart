import 'package:timezone/timezone.dart' as tz;

import '../../core/business_calendar.dart';

const _cities = {
  'UTC': 'Всемирное время',
  'Europe/Kaliningrad': 'Калининград',
  'Europe/Moscow': 'Москва',
  'Europe/Samara': 'Самара',
  'Asia/Yekaterinburg': 'Екатеринбург',
  'Asia/Omsk': 'Омск',
  'Asia/Novosibirsk': 'Новосибирск',
  'Asia/Krasnoyarsk': 'Красноярск',
  'Asia/Irkutsk': 'Иркутск',
  'Asia/Yakutsk': 'Якутск',
  'Asia/Vladivostok': 'Владивосток',
  'Asia/Magadan': 'Магадан',
  'Asia/Kamchatka': 'Петропавловск-Камчатский',
};

Map<String, String> timezones() {
  BusinessCalendar.initialize();
  final now = DateTime.now().millisecondsSinceEpoch;
  final names =
      tz.timeZoneDatabase.locations.keys.where((v) => v.contains('/')).toList()
        ..sort();
  return {
    for (final id in {..._cities.keys, ...names}) id: _label(id, now),
  };
}

String _label(String id, int now) {
  if (id == 'UTC') return 'UTC · Всемирное время';
  final minutes = tz.getLocation(id).timeZone(now).offset.inMinutes;
  final hour = minutes.abs() ~/ 60, part = minutes.abs() % 60;
  final offset =
      'UTC${minutes < 0 ? '−' : '+'}$hour${part == 0 ? '' : ':$part'}';
  final city = _cities[id];
  return '$offset · ${city == null ? id : '$city ($id)'}';
}
