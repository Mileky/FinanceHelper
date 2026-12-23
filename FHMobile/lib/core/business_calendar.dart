import 'package:timezone/data/latest_all.dart' as zones;
import 'package:timezone/timezone.dart' as tz;

import 'network/errors.dart';

class BusinessCalendar {
  BusinessCalendar(String name) : name = name.isEmpty ? 'UTC' : name {
    initialize();
    try {
      zone = tz.getLocation(this.name);
    } on tz.LocationNotFoundException {
      throw const ApiError('UNKNOWN_TIMEZONE');
    }
  }

  static void initialize() {
    if (!_initialized) {
      zones.initializeTimeZones();
      _initialized = true;
    }
  }

  static bool _initialized = false;
  final String name;
  late final tz.Location zone;

  DateTime dayAt(DateTime instant) {
    final local = tz.TZDateTime.from(instant, zone);
    return DateTime(local.year, local.month, local.day);
  }

  DateTime get today => dayAt(DateTime.now());
}
