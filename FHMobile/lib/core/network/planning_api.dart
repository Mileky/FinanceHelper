part of 'api.dart';

extension PlanningApi on FinanceApi {
  Future<List<Goal>> goals() => _all(
    (cursor) => _list(
      '/goals',
      Goal.fromJson,
      cursor: cursor,
      filters: const {'include_archived': 'true'},
    ),
  );
  Future<Goal> goal(String id) =>
      _read(_authorized('/goals/$id'), Goal.fromJson);
  Future<Reserve> reserve() => _read(_authorized('/reserve'), Reserve.fromJson);
  Future<Goal> createGoal(Json input, String key) => _read(
    _authorized('/goals', method: 'POST', body: input, key: key),
    Goal.fromJson,
  );
  Future<Goal> updateGoal(Goal goal, Json changes, String key) => _read(
    _authorized(
      '/goals/${goal.id}',
      method: 'PATCH',
      body: {...changes, 'expected_revision': goal.revision},
      key: key,
    ),
    Goal.fromJson,
  );
  Future<Reserve> configureReserve(Reserve reserve, Json changes, String key) =>
      _read(
        _authorized(
          '/reserve',
          method: 'PATCH',
          body: {...changes, 'expected_revision': reserve.revision},
          key: key,
        ),
        Reserve.fromJson,
      );

  Future<Fund> allocate(
    Fund fund,
    String accountId,
    String amount,
    String key,
  ) {
    final path = fund is Goal ? '/goals/${fund.id}' : '/reserve';
    return _read<Fund>(
      _authorized(
        '$path/allocations',
        method: 'POST',
        body: {
          'expected_revision': fund.revision,
          'account_id': accountId,
          'amount': amount,
        },
        key: key,
      ),
      fund is Goal ? Goal.fromJson : Reserve.fromJson,
    );
  }

  Future<Page<Json>> fundHistory(String id, String? cursor) =>
      _list('/fund-allocations/$id/revisions', (j) => j, cursor: cursor);

  Future<Page<PlanVersion>> _versionPage(String? cursor, bool scenarios) =>
      _list(
        scenarios ? '/scenarios' : '/plans/versions',
        PlanVersion.fromJson,
        cursor: cursor,
      );
  Future<List<PlanVersion>> versions({bool scenarios = false}) =>
      _all((cursor) => _versionPage(cursor, scenarios));
  Future<PlanVersion?> approvedPlan() async {
    String? cursor;
    do {
      final page = await _versionPage(cursor, false);
      for (final v in page.items) {
        if (v.approved) return v;
      }
      cursor = page.next;
    } while (cursor != null);
    return null;
  }

  Future<PlanVersion> version(String id, {bool scenario = false}) => _read(
    _authorized(scenario ? '/scenarios/$id' : '/plans/$id'),
    PlanVersion.fromJson,
  );
  Future<PlanVersion> planSource(String id) async {
    try {
      return await version(id);
    } on ApiError catch (e) {
      if (e.status != 404) rethrow;
      return version(id, scenario: true);
    }
  }

  Future<PlanVersion> previewPlan(Json input) => _read(
    _authorized('/scenarios/preview', method: 'POST', body: input),
    PlanVersion.fromJson,
  );
  Future<PlanVersion> savePlan(PlanSave kind, Json input, String key) => _read(
    _authorized(kind.path, method: 'POST', body: input, key: key),
    PlanVersion.fromJson,
  );
  Future<PlanVersion> cancelPlan(PlanVersion plan, String key) => _read(
    _authorized(
      '/plans/${plan.id}/cancel',
      method: 'POST',
      key: key,
      body: {'expected_revision': plan.revision, 'confirm': true},
    ),
    PlanVersion.fromJson,
  );

  Future<PlanVersion> approvePlan(PlanVersion plan, String key) => _read(
    _authorized(
      '/plans/${plan.id}/approve',
      method: 'POST',
      body: {'expected_revision': plan.revision, 'confirm': true},
      key: key,
    ),
    PlanVersion.fromJson,
  );
  Future<Json> planProgress(String id) => _authorized('/plans/$id/progress');
  Future<Json> comparePlans(PlanVersion a, PlanVersion b) => compareVersions(
    a.id!,
    b.id!,
    scenarios: a.status == 'SCENARIO' && b.status == 'SCENARIO',
  );
  Future<Json> compareVersions(
    String left,
    String right, {
    bool scenarios = false,
  }) => _authorized(
    scenarios ? '/scenarios/compare' : '/plans/compare',
    query: {'left': left, 'right': right},
  );
  Future<List<Json>> acceptedStrategies() async => (await _all(debtScenarios))
      .where(
        (s) => s['accepted_strategy'] != null && s['accepted_strategy'] != '',
      )
      .toList();
}
