import 'models.dart';

enum NoticeCategory {
  payments('PAYMENTS', 'Платежи', 'Сроки и просрочки по платежам'),
  budget('BUDGET', 'Бюджет', 'Приближение к лимиту и перерасход'),
  goals('GOALS', 'Накопления', 'Цели, подушка и плановые взносы'),
  deficit('DEFICIT', 'Риск дефицита', 'Нехватка денег по плану'),
  forecast('FORECAST', 'Прогноз', 'События появятся после подключения модели');

  const NoticeCategory(this.code, this.name, this.description);
  final String code, name, description;
  static NoticeCategory fromCode(String code) => values.singleWhere(
    (c) => c.code == code,
    orElse: () => throw const FormatException(),
  );
}

typedef Channel = ({bool inApp, bool push});

class NotificationSettings {
  NotificationSettings.fromJson(Json data)
    : revision = data['revision'] as int,
      leadDays = data['lead_days'] as int,
      channels = {
        for (final c in NoticeCategory.values)
          c: (
            inApp: data['channels'][c.code]['in_app'] as bool,
            push: data['channels'][c.code]['push'] as bool,
          ),
      };
  final int leadDays, revision;
  final Map<NoticeCategory, Channel> channels;

  Json changes(int days, Map<NoticeCategory, Channel> draft) {
    final diff = <String, Json>{
      for (final entry in draft.entries)
        if (channels[entry.key] != entry.value)
          entry.key.code: {
            'in_app': entry.value.inApp,
            'push': entry.value.push && entry.value.inApp,
          },
    };
    return {
      if (leadDays != days) 'lead_days': days,
      if (diff.isNotEmpty) 'channels': diff,
    };
  }
}

enum Destination {
  account('Открыть счёт'),
  event('Открыть событие'),
  budget('Открыть бюджет'),
  goal('Открыть цель'),
  reserve('Открыть подушку'),
  redirect('Открыть перенос'),
  plan('Открыть план');

  const Destination(this.label);
  final String label;
}

class NoticeTarget {
  const NoticeTarget(this.destination, [this.id]);
  final Destination destination;
  final String? id;

  static final _uuid = RegExp(
    r'^[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$',
  );
  static final _month = RegExp(r'^[0-9]{4}-(0[1-9]|1[0-2])$');
  static NoticeTarget? parse(String? path) => switch (path?.split('/')) {
    ['', 'accounts', final id] when _uuid.hasMatch(id) => NoticeTarget(
      Destination.account,
      id,
    ),
    ['', 'calendar', 'occurrences', final id] when _uuid.hasMatch(id) =>
      NoticeTarget(Destination.event, id),
    ['', 'budgets', final month]
        when _month.hasMatch(month) && !month.startsWith('0000') =>
      NoticeTarget(Destination.budget, month),
    ['', 'goals', final id] when _uuid.hasMatch(id) => NoticeTarget(
      Destination.goal,
      id,
    ),
    ['', 'reserve'] => const NoticeTarget(Destination.reserve),
    ['', 'debt-redirects', final id] when _uuid.hasMatch(id) => NoticeTarget(
      Destination.redirect,
      id,
    ),
    ['', 'plans', final id] when _uuid.hasMatch(id) => NoticeTarget(
      Destination.plan,
      id,
    ),
    _ => null,
  };
}

class InboxItem {
  InboxItem.fromJson(Json json)
    : id = json['id'] as String,
      category = NoticeCategory.fromCode(json['category'] as String),
      kind = json['kind'] as String,
      message = json['message'] as String,
      created = DateTime.parse(json['created_at'] as String),
      read = _time(json['read_at']),
      closed = _time(json['closed_at']),
      targetStatus = json['target_status'] as String,
      target = json['target_status'] == 'AVAILABLE'
          ? NoticeTarget.parse(json['target'] as String?)
          : null;

  static DateTime? _time(Object? value) =>
      value == null ? null : DateTime.parse(value as String);
  final String id, kind, message, targetStatus;
  final NoticeCategory category;
  final DateTime created;
  final DateTime? read, closed;
  final NoticeTarget? target;
  bool get unread => read == null && closed == null;
}
