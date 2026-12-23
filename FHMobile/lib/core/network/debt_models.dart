import 'models.dart';

enum DebtAction {
  terms('terms'),
  schedule('schedule-import'),
  pay('payments'),
  reconcile('reconciliations'),
  close('close'),
  statement('statements'),
  purchase('purchases'),
  refund('refunds');

  const DebtAction(this.path);
  final String path;
  bool get cardSource => this == purchase || this == refund;
}

List<String> notes(Json data, String key) =>
    (data[key] as List? ?? const []).cast<String>();

class Installment {
  Installment.fromJson(Json data)
    : id = data['id'] as String,
      due = DateTime.parse(data['due_date'] as String),
      amount = data['amount'] as String,
      paid = data['paid'] as String,
      remaining = data['remaining'] as String,
      source = data['source'] as String,
      status = data['status'] as String,
      split = data['split'] as Json?,
      balance = data['balance'] as String?;
  final String id, amount, paid, remaining, source, status;
  final DateTime due;
  final String? balance;
  final Json? split;
  bool get unpaid => remaining != '0.00' && status != 'PAID';
}

class Schedule {
  Schedule.fromJson(Json data)
    : revision = data['revision'] as int,
      effective = DateTime.parse(data['effective_from'] as String),
      source = data['source'] as String,
      terms = data['terms'] as Json,
      reference = data['reference'] as String?,
      sourceDate = data['source_date'] as String?,
      difference = data['difference'] as String?,
      assumptions = notes(data, 'assumptions'),
      alternative = data['alternative'] as Json?,
      items = [
        for (final entry in (data['items'] as List? ?? const []).cast<Json>())
          Installment.fromJson(entry),
      ];
  final int revision;
  final DateTime effective;
  final String source;
  final String? reference, sourceDate, difference;
  final Json terms;
  final Json? alternative;
  final List<String> assumptions;
  final List<Installment> items;
}

class Debt {
  Debt.fromJson(Json data)
    : id = data['id'] as String,
      revision = data['revision'] as int,
      name = data['name'] as String,
      kind = data['kind'] as String,
      creditor = data['creditor'] as String,
      zone = data['timezone'] as String,
      opening = DateTime.parse(data['opening_date'] as String),
      openingBalance = data['opening_balance'] as String,
      openingSource = data['opening_source'] as String,
      limit = data['credit_limit'] as String?,
      status = data['status'] as String,
      balance = data['balance'] as Json,
      overdue = data['overdue'] as String,
      schedule = Schedule.fromJson(data['schedule'] as Json),
      next = data['next'] == null
          ? null
          : Installment.fromJson(data['next'] as Json),
      interest = data['interest_paid'] as String,
      fees = data['fees_paid'] as String,
      penalties = data['penalties_paid'] as String,
      charges = data['planned_charges'] as String,
      statement = data['statement'] as Json?,
      lastFactId = data['last_fact']?['id'] as String?,
      grace = data['grace_status'] as String?,
      warnings = notes(data, 'warnings');
  final String id,
      name,
      kind,
      creditor,
      zone,
      openingBalance,
      openingSource,
      status,
      overdue,
      interest,
      fees,
      penalties,
      charges;
  final int revision;
  final DateTime opening;
  final Json balance;
  final Schedule schedule;
  final Installment? next;
  final Json? statement;
  final String? limit, grace, lastFactId;
  final List<String> warnings;
  String get principal => balance['ledger_accounted'] as String;
  bool get card => kind == 'CARD';
  bool get closed => status == 'CLOSED';
  Json get terms => schedule.terms;
  bool get calculated =>
      const {'ANNUITY', 'DIFFERENTIATED'}.contains(terms['method']);
  Installment? findRow(String id) =>
      schedule.items.where((row) => row.id == id).firstOrNull;
}

class PaymentMatch {
  PaymentMatch.fromJson(Json data)
    : id = data['id'] as String,
      debtId = data['debt_id'] as String,
      name = data['name'] as String,
      creditor = data['creditor'] as String,
      date = DateTime.parse(data['business_date'] as String),
      amount = data['amount'] as String,
      split = data['split'] as Json?,
      reversed = data['reversed'] as bool;

  final String id, debtId, name, creditor, amount;
  final DateTime date;
  final Json? split;
  final bool reversed;
}

class DebtFact {
  DebtFact.fromJson(Json data)
    : id = data['id'] as String,
      kind = data['kind'] as String,
      date = DateTime.parse(data['business_date'] as String),
      amount = data['amount'] as String,
      split = data['split'] as Json?,
      statement = data['statement'] as Json?,
      revision = data['revision'] as int? ?? 0,
      reversal = data['reversal'] as Json?,
      replaces = data['replaces_payment_id'] as String?,
      operationId = data['operation_id'] as String?,
      description = data['description'] as String?,
      merchant = data['merchant'] as String?,
      mcc = data['mcc'] as String?,
      matched = notes(data, 'matched_payment_ids'),
      allocations = [
        for (final part
            in (data['allocations'] as List? ?? const []).cast<Json>())
          Allocation.fromJson(part, 'EXPENSE'),
      ],
      early = data['early_amount'] as String?,
      option = data['early_option'] as String?,
      source = data['source'] as String,
      reference = data['reference'] as String?,
      category = (data['category'] as Json?)?['label'] as String?,
      accountId = data['account_id'] as String?,
      purchaseId = data['purchase_id'] as String?,
      installmentId = data['installment_id'] as String?,
      confirmed = data['confirmed_balance'] as String?;
  final int revision;
  final Json? reversal;
  final String? replaces, operationId, description, merchant, mcc;
  final List<String> matched;
  final List<Allocation> allocations;
  bool get activePayment => kind == 'PAYMENT' && reversal == null;
  final String id, kind, amount, source;
  final DateTime date;
  final Json? split, statement;
  final String? early,
      option,
      reference,
      category,
      accountId,
      purchaseId,
      installmentId,
      confirmed;
}

class DebtProposal {
  DebtProposal.fromJson(Json data)
    : amount = data['amount'] as String,
      split = data['split'] as Json?,
      source = data['source'] as String,
      assumptions = notes(data, 'assumptions');
  final String amount, source;
  final Json? split;
  final List<String> assumptions;
}

class ReconciliationPreview {
  ReconciliationPreview.fromJson(Json data)
    : difference = data['difference'] as String,
      reviewCreditor = data['review_creditor'] as bool,
      schedule = data['schedule'] == null
          ? null
          : Schedule.fromJson(data['schedule'] as Json);
  final String difference;
  final bool reviewCreditor;
  final Schedule? schedule;
}

class DebtRedirect {
  DebtRedirect.fromJson(Json data)
    : id = data['id'] as String,
      debtId = data['debt_id'] as String,
      name = data['name'] as String,
      amount = data['amount'] as String,
      firstMonth = data['first_month'] as String,
      status = data['status'] as String,
      strategy = data['strategy'] as String?,
      target = data['target_id'] as String?,
      proposal = data['proposal_id'] as String?;
  final String id, debtId, name, amount, firstMonth, status;
  final String? strategy, target, proposal;
  bool get open => status == 'OPEN';
  bool get proposed => status == 'PROPOSED' && proposal != null;
}

class DebtPlanRequest {
  DebtPlanRequest.strategy(String id, String strategy, String basis)
    : endpoint = '/debt-scenarios/$id/apply',
      redirect = false,
      fields = Map.unmodifiable({'strategy': strategy, 'basis': basis});
  DebtPlanRequest.redirect(
    String id, {
    required String amount,
    String? strategy,
    String? target,
  }) : endpoint = '/debt-redirects/$id',
       redirect = true,
       fields = Map.unmodifiable({
         'amount': amount,
         'strategy': ?strategy,
         'target_id': ?target,
       });
  final String endpoint;
  final bool redirect;
  final Json fields;
  String get applyPath => redirect ? '$endpoint/apply' : endpoint;
}

class DebtPlanPreview {
  DebtPlanPreview.fromJson(Json data)
    : basis = data['basis'] as String,
      strategy = data['strategy'] as String?,
      target = data['target_id'] as String?,
      warnings = notes(data, 'warnings'),
      options = (data['options'] as List).cast<Json>() {
    if (basis.isEmpty) throw const FormatException();
  }
  final String basis;
  final String? strategy, target;
  final List<String> warnings;
  final List<Json> options;
}
