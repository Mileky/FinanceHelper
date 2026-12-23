import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show ValueNotifier, defaultTargetPlatform, kIsWeb;
import 'package:http/http.dart' as http;

import '../auth/token_store.dart';
import '../auth/session_lock.dart'
    if (dart.library.js_interop) '../auth/session_lock_web.dart';
import '../business_calendar.dart';
import '../ui/money.dart' show monthKey;
import 'errors.dart';
import 'models.dart';
import 'budget_models.dart';
import 'operation_input.dart';
import 'classification.dart';
import 'history_filter.dart';
import 'calendar_models.dart';
import 'debt_models.dart';
import 'planning_models.dart';
import 'import_models.dart';
import 'analytics_models.dart';
import 'profile_models.dart';
import 'notification_models.dart';
import 'insight_models.dart';

part 'calendar_api.dart';
part 'debt_api.dart';
part 'planning_api.dart';
part 'import_api.dart';
part 'analytics_api.dart';
part 'profile_api.dart';
part 'notification_api.dart';
part 'insight_api.dart';

enum ExitReason { passwordChanged, deleted }

class FinanceApi {
  FinanceApi(this.origin, TokenStore store, this._client) : _store = store;
  FinanceApi.web(this.origin, this._client) : _store = null;
  String? _webSession;
  final Uri origin;
  final TokenStore? _store;
  final http.Client _client;
  final signedIn = ValueNotifier(false);
  ExitReason? _lastExit;
  ExitReason? get lastExit => _lastExit;
  String? _access;
  Future<void>? _refreshing;
  int _session = 0;

  Future<Json> _send(
    String path, {
    String method = 'GET',
    Json? body,
    StatementFile? statement,
    String? access,
    Map<String, String>? query,
    String? key,
    String? confirmation,
  }) async {
    final url = origin.replace(path: path, queryParameters: query);
    final http.BaseRequest request;
    if (statement != null) {
      final form = http.MultipartRequest(method, url);
      form.files.add(
        http.MultipartFile.fromBytes(
          'file',
          statement.bytes,
          filename: statement.name,
        ),
      );
      if (body != null) {
        form.files.add(
          http.MultipartFile.fromString('options', jsonEncode(body)),
        );
      }
      request = form;
    } else {
      final json = http.Request(method, url);
      if (body != null) {
        json.headers['Content-Type'] = 'application/json';
        json.bodyBytes = utf8.encode(jsonEncode(body));
      }
      request = json;
    }
    request.followRedirects = false;
    request.headers.addAll({
      'Accept': 'application/json',
      if (_store == null &&
          (path.startsWith('/api/v1/auth/') ||
              path == '/api/v1/me/delete')) ...{
        'X-Finance-Web': '1',
        'X-Finance-Session': ?_webSession,
      },
      if (access != null) 'Authorization': 'Bearer $access',
      'Idempotency-Key': ?key,
      'Allocation-Confirmation': ?confirmation,
    });
    try {
      final response = await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(Duration(seconds: statement == null ? 15 : 60));
      final status = response.statusCode;
      if (status == 204) return {};
      final data = jsonDecode(utf8.decode(response.bodyBytes)) as Json;
      if (status < 200 || status >= 300) {
        final error = data['error'] as Json;
        throw ApiError(
          error['code'] as String,
          status: status,
          details: error['details'] as Json?,
        );
      }
      return data;
    } on http.ClientException {
      throw const ApiError('NETWORK');
    } on TimeoutException {
      throw const ApiError('NETWORK');
    } on FormatException {
      throw const ApiError('INVALID_RESPONSE');
    } on TypeError {
      throw const ApiError('INVALID_RESPONSE');
    }
  }

  Future<void> ready() async {
    if ((await _send('/health/ready'))['status'] != 'ok') {
      throw const ApiError('SERVICE_UNAVAILABLE');
    }
  }

  Future<Json> _public(String path, Json body) =>
      _send('/api/v1/auth/$path', method: 'POST', body: body);

  Future<void> register(String email, String password) =>
      _public('register', {'email': email, 'password': password});
  Future<void> verify(String code) => _public('verify-email', {'token': code});
  Future<void> resend(String email) =>
      _public('resend-verification', {'email': email});
  Future<void> forgot(String email) =>
      _public('password/forgot', {'email': email});
  Future<void> reset(String code, String password) =>
      _public('password/reset', {'token': code, 'new_password': password});

  Future<void> login(String email, String password) async {
    if (_store == null) {
      return withSessionLock(() async {
        final data = await _public('web/login', {
          'email': email,
          'password': password,
          'device_label': 'Браузер',
        });
        _acceptWeb(data);
      });
    }
    final response = await _public('login', {
      'email': email,
      'password': password,
      'device_label': kIsWeb ? 'Браузер' : defaultTargetPlatform.name,
    });
    await _accept(response);
  }

  Future<T> _storage<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on Exception {
      throw const ApiError('STORAGE');
    }
  }

  void _acceptWeb(Json data) {
    final id = data['session_id'], access = data['access_token'];
    if (id is! String || id.isEmpty || access is! String || access.isEmpty) {
      throw const ApiError('INVALID_RESPONSE');
    }
    if (_webSession != null && id != _webSession) {
      throw const ApiError('UNAUTHORIZED', status: 401);
    }
    _webSession = id;
    _access = access;
    _lastExit = null;
    signedIn.value = true;
  }

  Future<void> _accept(Json response) async {
    final Tokens tokens;
    try {
      tokens = Tokens.fromJson(response);
    } on TypeError {
      throw const ApiError('INVALID_RESPONSE');
    }
    await _storage(() => _store!.save(tokens.refresh));
    _access = tokens.access;
    _lastExit = null;
    signedIn.value = true;
  }

  Future<void> _forget([ExitReason? reason]) async {
    _lastExit = reason;
    _session++;
    _access = null;
    signedIn.value = false;
    _webSession = null;
    if (_store != null) await _storage(() => _store.save(null));
  }

  Future<void> restore() async {
    final refresh = _store == null ? null : await _storage(_store.read);
    if (_store != null && refresh == null) return;
    try {
      await _renew(refresh);
    } on ApiError catch (e) {
      if (e.status != 401) rethrow;
    }
  }

  Future<void> _renew([String? saved]) async {
    final session = _session;
    try {
      if (_store == null) {
        return await withSessionLock(() async {
          if (session != _session) return;
          final data = await _send('/api/v1/auth/web/refresh', method: 'POST');
          if (session != _session) return;
          if (data.isEmpty) throw const ApiError('UNAUTHORIZED', status: 401);
          _acceptWeb(data);
        });
      }
      final token = saved ?? await _storage(_store.read);
      if (token == null) throw const ApiError('UNAUTHORIZED', status: 401);
      final result = await _public('refresh', {'refresh_token': token});
      if (_session == session) await _accept(result);
    } on ApiError catch (e) {
      if (e.status == 401 && _session == session) await _forget();
      rethrow;
    }
  }

  Future<Json> _authorized(
    String path, {
    String method = 'GET',
    Json? body,
    StatementFile? statement,
    Map<String, String>? query,
    String? key,
    String? confirmation,
  }) async {
    final session = _session;
    final access = _access;
    if (access == null) throw const ApiError('UNAUTHORIZED', status: 401);
    Future<Json> send(String bearer) => _send(
      '/api/v1$path',
      access: bearer,
      statement: statement,
      method: method,
      body: body,
      query: query,
      key: key,
      confirmation: confirmation,
    );
    try {
      return await send(access);
    } on ApiError catch (e) {
      if (e.status != 401 ||
          e.code == 'INVALID_CREDENTIALS' ||
          session != _session) {
        rethrow;
      }
      if (_access == access) {
        await (_refreshing ??= _renew().whenComplete(() => _refreshing = null));
      }
      if (_access == null || session != _session) rethrow;
      try {
        return await send(_access!);
      } on ApiError catch (retry) {
        if (retry.status == 401 &&
            retry.code != 'INVALID_CREDENTIALS' &&
            session == _session) {
          await _forget();
        }
        rethrow;
      }
    }
  }

  Future<BusinessCalendar> calendar() => _read(
    _authorized('/me'),
    (data) => BusinessCalendar(data['timezone'] as String),
  );

  Future<void> logout() async {
    await _authorized('/auth/logout', method: 'POST');
    await _forget();
  }

  Future<void> revoke(String id) => _authorized(
    '/auth/sessions/${Uri.encodeComponent(id)}',
    method: 'DELETE',
  );

  Future<T> _read<T>(Future<Json> response, T Function(Json) decode) async {
    try {
      return decode(await response);
    } on TypeError {
      throw const ApiError('INVALID_RESPONSE');
    } on FormatException {
      throw const ApiError('INVALID_RESPONSE');
    } on ArgumentError {
      throw const ApiError('INVALID_RESPONSE');
    }
  }

  Future<Page<T>> _list<T>(
    String path,
    T Function(Json) decode, {
    String? cursor,
    Map<String, String> filters = const {},
  }) => _read(
    _authorized(path, query: {...filters, 'cursor': ?cursor}),
    (data) => Page.parse(data, decode),
  );

  Future<Page<DeviceSession>> sessions([String? cursor]) =>
      _list('/auth/sessions', DeviceSession.fromJson, cursor: cursor);

  Future<Page<Account>> accounts({String? cursor, bool archived = false}) =>
      _list(
        '/accounts',
        Account.fromJson,
        cursor: cursor,
        filters: {if (archived) 'include_archived': 'true'},
      );

  Future<Account> account(String id) =>
      _read(_authorized('/accounts/$id'), Account.fromJson);

  Future<Account> createAccount({
    required String name,
    required AccountKind kind,
    required String balance,
    required String date,
    required String key,
  }) => _read(
    _authorized(
      '/accounts',
      method: 'POST',
      key: key,
      body: {
        'name': name,
        'kind': kind.code,
        'opening_balance': balance,
        'opening_date': date,
      },
    ),
    Account.fromJson,
  );

  Future<Account> updateAccount(
    Account account, {
    required String name,
    required AccountKind kind,
    required String key,
  }) => _read(
    _authorized(
      '/accounts/${account.id}',
      method: 'PATCH',
      key: key,
      body: {
        'expected_revision': account.revision,
        if (name != account.name) 'name': name,
        if (kind != account.kind) 'kind': kind.code,
      },
    ),
    Account.fromJson,
  );

  Future<Reconciliation> reconcile(
    Account account, {
    required String actual,
    required String key,
    String reason = '',
    String? confirmation,
  }) => _read(
    _authorized(
      '/accounts/${account.id}/reconcile',
      method: 'POST',
      key: key,
      confirmation: confirmation,
      body: {
        'expected_revision': account.revision,
        'actual_balance': actual,
        if (reason.trim().isNotEmpty) 'reason': reason.trim(),
      },
    ),
    Reconciliation.fromJson,
  );

  Future<String> historicalBalance(String id, String day) => _read(
    _authorized('/accounts/$id/balance', query: {'as_of': day}),
    (data) {
      if (data['account_id'] != id || data['as_of'] != day) {
        throw const ApiError('INVALID_RESPONSE');
      }
      return data['balance'] as String;
    },
  );

  Future<Account> archive(
    Account account,
    String key, {
    String? linksVersion,
    String? confirmation,
  }) => _read(
    _authorized(
      '/accounts/${account.id}/archive',
      method: 'POST',
      key: key,
      confirmation: confirmation,
      body: {
        'expected_revision': account.revision,
        if (linksVersion != null) ...{
          'confirm_links': true,
          'links_version': linksVersion,
        },
      },
    ),
    Account.fromJson,
  );

  Future<Page<AccountMovement>> movements(String id, String? cursor) => _list(
    '/accounts/$id/movements',
    AccountMovement.fromJson,
    cursor: cursor,
    filters: const {'limit': '50'},
  );

  Future<Page<Operation>> history(String accountId, [String? cursor]) => _list(
    '/operations',
    Operation.fromJson,
    cursor: cursor,
    filters: {'account_id': accountId, 'limit': '20'},
  );

  Future<Page<Operation>> operations({
    HistoryFilter filter = const HistoryFilter(),
    String search = '',
    String? purchaseId,
    String? cursor,
  }) => _list(
    '/operations',
    Operation.fromJson,
    cursor: cursor,
    filters: {
      ...filter.query,
      if (search.trim().isNotEmpty) 'q': search.trim(),
      'purchase_id': ?purchaseId,
      'limit': '20',
    },
  );

  Future<Totals> totals(String from, String to) => _read(
    _authorized('/operations/summary', query: {'from': from, 'to': to}),
    Totals.fromJson,
  );

  Future<List<T>> _all<T>(Future<Page<T>> Function(String?) fetch) async {
    final result = <T>[];
    String? cursor;
    do {
      final page = await fetch(cursor);
      result.addAll(page.items);
      cursor = page.next;
    } while (cursor != null);
    return result;
  }

  Future<List<Account>> accountChoices() =>
      _all((cursor) => accounts(cursor: cursor, archived: true));

  Future<List<Category>> categories({bool archived = false}) async {
    final pages = await Future.wait([
      for (final catalog in ['system', 'user'])
        _all<Category>(
          (cursor) => _list(
            '/categories/$catalog',
            Category.fromJson,
            cursor: cursor,
            filters: {
              if (archived && catalog == 'user') 'include_archived': 'true',
            },
          ),
        ),
    ]);
    return pages.expand((items) => items).toList();
  }

  Future<Category> saveCategory({
    required String name,
    required Category parent,
    required bool necessary,
    required String key,
    Category? previous,
  }) => _read(
    _authorized(
      previous == null ? '/categories/user' : '/categories/user/${previous.id}',
      method: previous == null ? 'POST' : 'PUT',
      key: key,
      body: {
        'name': name.trim(),
        'kind': parent.kind,
        'system_code': parent.code,
        'default_necessity': parent.kind == 'EXPENSE' && necessary,
        if (previous != null) 'expected_revision': previous.revision,
      },
    ),
    Category.fromJson,
  );

  Future<Category> archiveCategory(Category category, String key) => _read(
    _authorized(
      '/categories/user/${category.id}',
      method: 'DELETE',
      key: key,
      body: {'expected_revision': category.revision},
    ),
    Category.fromJson,
  );

  Future<List<ClassificationRule>> rules() => _all(
    (cursor) => _list(
      '/classification-rules',
      ClassificationRule.fromJson,
      cursor: cursor,
    ),
  );

  Future<ClassificationRule> saveRule({
    required String categoryId,
    required String merchant,
    required String description,
    required String mcc,
    required int priority,
    required bool enabled,
    required String key,
    ClassificationRule? previous,
  }) => _read(
    _authorized(
      previous == null
          ? '/classification-rules'
          : '/classification-rules/${previous.id}',
      method: previous == null ? 'POST' : 'PUT',
      key: key,
      body: {
        'user_category_id': categoryId,
        'priority': priority,
        'enabled': enabled,
        if (merchant.isNotEmpty) 'merchant': merchant,
        if (description.isNotEmpty) 'description': description,
        if (mcc.isNotEmpty) 'mcc': mcc,
        if (previous != null) 'expected_revision': previous.revision,
      },
    ),
    ClassificationRule.fromJson,
  );

  Future<ClassificationRule> disableRule(ClassificationRule rule, String key) =>
      _read(
        _authorized(
          '/classification-rules/${rule.id}',
          method: 'DELETE',
          key: key,
          body: {'expected_revision': rule.revision},
        ),
        ClassificationRule.fromJson,
      );

  Future<CategorySuggestion> suggestCategory(
    String kind, {
    String merchant = '',
    String description = '',
    String mcc = '',
  }) => _read(
    _authorized(
      '/classification-rules/suggest',
      method: 'POST',
      body: {
        'kind': kind,
        if (merchant.isNotEmpty) 'merchant': merchant,
        if (description.isNotEmpty) 'description': description,
        if (mcc.isNotEmpty) 'mcc': mcc,
      },
    ),
    (data) => CategorySuggestion.fromJson(data, kind),
  );

  Future<Operation> operation(String id) =>
      _read(_authorized('/operations/$id'), Operation.fromJson);

  Future<Page<OperationRevision>> revisions(String id, String? cursor) => _list(
    '/operations/$id/revisions',
    OperationRevision.fromJson,
    cursor: cursor,
  );

  Future<Operation> saveOperation(
    OperationInput input, {
    required String key,
    Operation? previous,
    String? confirmation,
  }) {
    final path = previous != null
        ? '/operations/${previous.id}'
        : input.kind == 'TRANSFER'
        ? '/transfers'
        : '/operations';
    return _read(
      _authorized(
        path,
        method: previous == null ? 'POST' : 'PATCH',
        key: key,
        confirmation: confirmation,
        body: input.toJson(previous),
      ),
      Operation.fromJson,
    );
  }

  Future<Operation> refund({
    required String purchaseId,
    required String accountId,
    required String day,
    required String amount,
    required String note,
    required Map<String, String> parts,
    required String key,
    String? confirmation,
  }) => _read(
    _authorized(
      '/operations/$purchaseId/refunds',
      method: 'POST',
      key: key,
      confirmation: confirmation,
      body: {
        'account_id': accountId,
        'business_date': day,
        'amount': amount,
        if (note.isNotEmpty) 'description': note,
        if (parts.isNotEmpty)
          'allocations': [
            for (final e in parts.entries)
              {'allocation_id': e.key, 'amount': e.value},
          ],
      },
    ),
    Operation.fromJson,
  );

  Future<Operation> deleteOperation(
    Operation operation,
    String key, [
    String? confirmation,
  ]) => _read(
    _authorized(
      '/operations/${operation.id}',
      method: 'DELETE',
      key: key,
      confirmation: confirmation,
      body: {'expected_revision': operation.revision},
    ),
    Operation.fromJson,
  );

  Future<BudgetSummary> budget(String month) =>
      _read(_authorized('/budgets/$month'), BudgetSummary.fromJson);

  Future<Page<BudgetVersion>> budgetVersions(String month, String? cursor) =>
      _list(
        '/budgets/$month/versions',
        BudgetVersion.fromJson,
        cursor: cursor,
        filters: const {'limit': '20'},
      );

  Future<BudgetProposal> proposal(String month) =>
      _read(_authorized('/budgets/$month/proposal'), BudgetProposal.fromJson);

  Future<BudgetVersion> saveBudget(
    BudgetSummary base,
    String total,
    List<BudgetLimit> limits,
    String key,
  ) => _read(
    _authorized(
      '/budgets/${base.month}',
      method: 'PUT',
      key: key,
      body: {
        'expected_revision': base.revision,
        'total_limit': total,
        'limits': [for (final limit in limits) limit.toJson()],
      },
    ),
    BudgetVersion.fromJson,
  );

  Future<BudgetVersion> confirmBudget(
    String month,
    BudgetVersion draft,
    String key,
  ) => _read(
    _authorized(
      '/budgets/$month/confirm',
      method: 'POST',
      key: key,
      body: {'expected_revision': draft.revision},
    ),
    BudgetVersion.fromJson,
  );
}
