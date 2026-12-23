part of 'api.dart';

extension CalendarApi on FinanceApi {
  Future<CalendarCatalog> calendarCatalog() async {
    final accounts = await accountChoices();
    return CalendarCatalog(accounts, await categories(archived: true));
  }

  Future<List<CalendarSource>> calendarSources(String kind) {
    final path = switch (kind) {
      'DEBT' => '/debts',
      'GOAL' => '/goals',
      'RECURRING' => '/recurrences',
      _ => throw ArgumentError.value(kind),
    };
    return _all<CalendarSource>(
      (cursor) => _list(
        path,
        (item) => (id: item['id'] as String, name: item['name'] as String),
        cursor: cursor,
        filters: {if (kind == 'GOAL') 'include_archived': 'true'},
      ),
    );
  }

  Future<Recurrence> recurrence(String id) =>
      _read(_authorized('/recurrences/$id'), Recurrence.fromJson);

  Future<List<Recurrence>> recurrences() => _all<Recurrence>(
    (cursor) => _list(
      '/recurrences',
      Recurrence.fromJson,
      cursor: cursor,
      filters: const {'limit': '100'},
    ),
  );

  Future<Recurrence> saveRecurrence(
    RecurrenceInput input,
    String key, {
    Recurrence? previous,
    String? effective,
  }) => _read(
    _authorized(
      previous == null ? '/recurrences' : '/recurrences/${previous.id}',
      method: previous == null ? 'POST' : 'PUT',
      key: key,
      body: {
        ...input.toJson(),
        if (previous != null) ...{
          'expected_revision': previous.revision,
          'effective_from': effective!,
        },
      },
    ),
    Recurrence.fromJson,
  );

  Future<Recurrence> changeRecurrence(
    Recurrence rule,
    RuleAction action,
    String effective,
    String key,
  ) {
    final cancel = action == RuleAction.cancel;
    final path = '/recurrences/${rule.id}';
    return _read(
      _authorized(
        cancel ? path : '$path/${action.name}',
        method: cancel ? 'DELETE' : 'POST',
        key: key,
        body: {'expected_revision': rule.revision, 'effective_from': effective},
      ),
      Recurrence.fromJson,
    );
  }

  Future<List<Occurrence>> occurrences(
    String from,
    String to, {
    CalendarFilters filters = const CalendarFilters(),
  }) => _all<Occurrence>(
    (cursor) => _list(
      '/calendar/occurrences',
      Occurrence.fromJson,
      cursor: cursor,
      filters: {'from': from, 'to': to, ...filters.query, 'limit': '100'},
    ),
  );

  Future<Occurrence?> goalContribution(Goal goal, DateTime day) async {
    final period = monthKey(day);
    final end = DateTime(day.year, day.month + 1, 0).day;
    final events = await occurrences(
      '$period-01',
      '$period-$end',
      filters: CalendarFilters(
        kind: 'GOAL',
        goal: (id: goal.id, name: goal.name),
      ),
    );
    return events
        .where(
          (e) =>
              e.kind == 'GOAL' &&
              e.goalId == goal.id &&
              monthKey(e.due) == period &&
              (e.pending || e.status == 'PAID'),
        )
        .firstOrNull;
  }

  Future<Occurrence> occurrence(String id) =>
      _read(_authorized('/calendar/occurrences/$id'), Occurrence.fromJson);

  Future<Occurrence> _eventCommand(
    Occurrence event,
    String route,
    String key, {
    Json fields = const {},
    String? confirmation,
    String method = 'POST',
  }) => _read(
    _authorized(
      '/calendar/occurrences/${event.id}/$route',
      method: method,
      key: key,
      confirmation: confirmation,
      body: {'expected_revision': event.revision, ...fields},
    ),
    Occurrence.fromJson,
  );

  Future<Occurrence> confirmOccurrence(
    Occurrence event, {
    required String accountId,
    required String day,
    required String amount,
    required String key,
    Category? category,
    String? adjusted,
    String? confirmation,
  }) => _eventCommand(
    event,
    'confirm',
    key,
    confirmation: confirmation,
    fields: {
      'account_id': accountId,
      'business_date': day,
      'amount': amount,
      'category': ?category?.reference,
      'adjusted_amount': ?adjusted,
    },
  );

  Future<Occurrence> matchOccurrence(
    Occurrence event,
    String operationId,
    String key, {
    String? adjusted,
  }) => _eventCommand(
    event,
    'matches',
    key,
    fields: {'operation_id': operationId, 'adjusted_amount': ?adjusted},
  );

  Future<Occurrence> unmatchOccurrence(
    Occurrence event,
    String operationId,
    String key,
  ) => _eventCommand(event, 'matches/$operationId', key, method: 'DELETE');

  Future<Occurrence> skipOccurrence(Occurrence event, String key) =>
      _eventCommand(event, 'skip', key);
}
