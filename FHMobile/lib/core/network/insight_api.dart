part of 'api.dart';

extension InsightApi on FinanceApi {
  Future<Outlook> outlook() =>
      _read(_authorized('/forecasts/current'), Outlook.fromJson);
  Future<Outlook> recordOutlook(String key) => _read(
    _authorized('/forecasts', method: 'POST', key: key),
    Outlook.fromJson,
  );
  Future<Page<Outlook>> outlooks(String? cursor) => _list(
    '/forecasts',
    Outlook.fromJson,
    cursor: cursor,
    filters: const {'limit': '10'},
  );
  Future<Page<Advice>> advicePage(String? cursor) =>
      _list('/recommendations', Advice.fromJson, cursor: cursor);
  Future<List<Advice>> advice() => _all(advicePage);
  Future<PlanVersion> acceptAdvice(Advice item, String key) => _read(
    _authorized(
      '/recommendations/${item.id}/accept',
      method: 'POST',
      body: item.decision,
      key: key,
    ),
    PlanVersion.fromJson,
  );
  Future<Advice> dismissAdvice(Advice item, String key) => _read(
    _authorized(
      '/recommendations/${item.id}/dismiss',
      method: 'POST',
      body: item.decision,
      key: key,
    ),
    Advice.fromJson,
  );
}
