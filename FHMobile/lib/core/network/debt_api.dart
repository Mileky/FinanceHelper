part of 'api.dart';

extension DebtApi on FinanceApi {
  Future<List<Debt>> debts() =>
      _all<Debt>((cursor) => _list('/debts', Debt.fromJson, cursor: cursor));
  Future<Debt> debt(String id) =>
      _read(_authorized('/debts/$id'), Debt.fromJson);
  Future<Json> debtDashboard(String month) =>
      _authorized('/debts/dashboard', query: {'month': month});
  Future<Json> debtBalance(String id, String day) =>
      _authorized('/debts/$id/balance', query: {'as_of': day});
  Future<PaymentMatch> paymentById(String id) async {
    final page = await _list(
      '/debt-payments',
      PaymentMatch.fromJson,
      filters: {'payment_id': id},
    );
    final payment = page.items.where((p) => p.id == id).firstOrNull;
    if (payment == null) throw const ApiError('NOT_FOUND', status: 404);
    return payment;
  }

  Future<List<PaymentMatch>> matchingPayments({
    required String accountId,
    required String date,
    required String amount,
  }) => _all<PaymentMatch>(
    (cursor) => _list(
      '/debt-payments',
      PaymentMatch.fromJson,
      cursor: cursor,
      filters: {
        'account_id': accountId,
        'business_date': date,
        'amount': amount,
      },
    ),
  );

  Future<List<DebtFact>> debtFacts(String id) => _all<DebtFact>(
    (cursor) => _list('/debts/$id/facts', DebtFact.fromJson, cursor: cursor),
  );
  Future<Page<Schedule>> schedules(String id, String? cursor) =>
      _list('/debts/$id/schedule', Schedule.fromJson, cursor: cursor);
  Future<Debt> createDebt(Json draft, String key) => _read(
    _authorized('/debts', method: 'POST', key: key, body: draft),
    Debt.fromJson,
  );

  Future<Debt> recordDebt(
    Debt debt,
    DebtAction action,
    Json fields,
    String key, {
    String? confirmation,
  }) {
    final resource = action.cardSource ? 'credit-card-sources' : 'debts';
    return _read(
      _authorized(
        '/$resource/${debt.id}/${action.path}',
        method: 'POST',
        key: key,
        confirmation: confirmation,
        body: {...fields, 'expected_revision': debt.revision},
      ),
      Debt.fromJson,
    );
  }

  Future<Debt> changePayment(
    Debt debt,
    DebtFact payment,
    String reason,
    String key, {
    Json? replacement,
    String? confirmation,
  }) => _read(
    _authorized(
      '/debts/${debt.id}/payments/${payment.id}/${replacement == null ? 'reverse' : 'correct'}',
      method: 'POST',
      key: key,
      confirmation: confirmation,
      body: {
        ...?replacement,
        'expected_revision': debt.revision,
        'confirm': true,
        'reason': reason,
      },
    ),
    Debt.fromJson,
  );

  Future<ReconciliationPreview> previewReconciliation(Debt debt, Json draft) =>
      _read(
        _authorized(
          '/debts/${debt.id}/reconciliations/preview',
          method: 'POST',
          body: {...draft, 'expected_revision': debt.revision},
        ),
        ReconciliationPreview.fromJson,
      );

  Future<Json> previewStatement(Debt debt, Json draft) => _authorized(
    '/debts/${debt.id}/statements/preview',
    method: 'POST',
    body: {...draft, 'expected_revision': debt.revision},
  );

  Future<Schedule> scheduleBefore(Debt debt, int revision) async {
    String? cursor;
    do {
      final page = await schedules(debt.id, cursor);
      for (final schedule in page.items) {
        if (schedule.revision < revision) return schedule;
      }
      cursor = page.next;
    } while (cursor != null);
    throw const ApiError('FINANCE_CONFLICT', status: 409);
  }

  Future<DebtProposal> proposePayment(Debt debt, Json draft) => _read(
    _authorized(
      '/debts/${debt.id}/payment-proposal',
      method: 'POST',
      body: {...draft, 'expected_revision': debt.revision},
    ),
    DebtProposal.fromJson,
  );
  Future<Schedule> previewSchedule(Debt debt, Json draft) => _read(
    _authorized(
      '/debts/${debt.id}/schedule-import/preview',
      method: 'POST',
      body: {...draft, 'expected_revision': debt.revision},
    ),
    Schedule.fromJson,
  );
  Future<Json> simulateDebts(Json draft) =>
      _authorized('/debts/simulate', method: 'POST', body: draft);
  Future<Json> saveDebtScenario(Json draft, String key) =>
      _authorized('/debt-scenarios', method: 'POST', key: key, body: draft);
  Future<Page<Json>> debtScenarios(String? cursor) =>
      _list('/debt-scenarios', (json) => json, cursor: cursor);
  Future<Json> acceptDebtScenario(String id, String strategy, String key) =>
      _authorized(
        '/debt-scenarios/$id/accept',
        method: 'POST',
        key: key,
        body: {'strategy': strategy, 'confirm': true},
      );

  Future<List<DebtRedirect>> debtRedirects() => _all<DebtRedirect>(
    (cursor) => _list('/debt-redirects', DebtRedirect.fromJson, cursor: cursor),
  );
  Future<DebtRedirect> debtRedirect(String id) =>
      _read(_authorized('/debt-redirects/$id'), DebtRedirect.fromJson);
  Future<DebtRedirect> dismissDebtRedirect(String id, String key) => _read(
    _authorized(
      '/debt-redirects/$id/dismiss',
      method: 'POST',
      key: key,
      body: {'confirm': true},
    ),
    DebtRedirect.fromJson,
  );
  Future<DebtPlanPreview> previewDebtPlan(DebtPlanRequest request) => _read(
    _authorized(
      '${request.endpoint}/preview',
      method: 'POST',
      body: request.fields,
    ),
    DebtPlanPreview.fromJson,
  );
  Future<PlanVersion> applyDebtPlan(
    DebtPlanRequest request,
    String basis,
    String alternative,
    String key,
  ) => _read(
    _authorized(
      request.applyPath,
      method: 'POST',
      key: key,
      body: {
        ...request.fields,
        'basis': basis,
        'alternative': alternative,
        'confirm': true,
      },
    ),
    (data) {
      final proposal = PlanVersion.fromJson(data['proposal'] as Json);
      if (proposal.id == null || proposal.status != 'PROPOSED') {
        throw const FormatException();
      }
      return proposal;
    },
  );
}
