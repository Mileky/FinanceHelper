part of 'api.dart';

extension AnalyticsApi on FinanceApi {
  Future<List<ReportMonth>> monthlyReports(ReportQuery query) async {
    if (!query.valid) throw const ApiError('INVALID_QUERY');
    final months = <ReportMonth>[];
    String? cursor;
    do {
      final page = await _list(
        '/analytics/monthly',
        ReportMonth.fromJson,
        filters: {...query.parameters, 'limit': '12'},
        cursor: cursor,
      );
      for (final item in page.items) {
        if (months.length >= query.length ||
            item.period != monthKey(addMonths(query.from, months.length))) {
          throw const ApiError('INVALID_RESPONSE');
        }
        months.add(item);
      }
      cursor = page.next;
      if (cursor != null &&
          (page.items.isEmpty || cursor != months.last.period)) {
        throw const ApiError('INVALID_RESPONSE');
      }
    } while (cursor != null);
    if (months.length != query.length) throw const ApiError('INVALID_RESPONSE');
    return months;
  }

  Future<List<Json>> goalForecasts(DateTime day) => _read(
    _authorized('/analytics/kpis', query: {'month': monthKey(day)}),
    (data) {
      final kpis = data['kpis'] as Json;
      if (data['period'] != monthKey(day) || kpis['month'] != monthKey(day)) {
        throw const ApiError('INVALID_RESPONSE');
      }
      return (kpis['goals'] as List).cast<Json>().toList();
    },
  );

  Future<MonthlyOverview> analyticsOverview(String period) => _read(
    _authorized('/analytics/overview', query: {'month': period}),
    (json) {
      final data = MonthlyOverview.fromJson(json);
      if (data.month.period != period || json['kpis']['month'] != period) {
        throw const ApiError('INVALID_RESPONSE');
      }
      return data;
    },
  );
}
