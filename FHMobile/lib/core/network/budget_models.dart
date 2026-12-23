import 'models.dart';

class BudgetLimit {
  const BudgetLimit(this.category, this.amount);
  BudgetLimit.fromJson(Json json)
    : category = Category.snapshot(json['category'] as Json, 'EXPENSE'),
      amount = json['amount'] as String;
  final Category category;
  final String amount;

  Json toJson() => {'category': category.reference, 'amount': amount};
}

class BudgetVersion {
  BudgetVersion.fromJson(Json json)
    : recalculations = (json['recalculations'] as List? ?? const [])
          .cast<Json>()
          .map(BudgetRecalculation.fromJson)
          .toList(),
      revision = json['revision'] as int,
      total = json['total_limit'] as String,
      approved = json['status'] == 'APPROVED',
      exceedsTotal = (json['warnings'] as List).contains(
        'CATEGORY_LIMITS_EXCEED_TOTAL',
      ),
      limits = (json['limits'] as List)
          .cast<Json>()
          .map(BudgetLimit.fromJson)
          .toList(),
      created = DateTime.parse(json['created_at'] as String).toLocal();

  final List<BudgetRecalculation> recalculations;
  final String total;
  final int revision;
  final bool approved, exceedsTotal;
  final List<BudgetLimit> limits;
  final DateTime created;
}

class BudgetProgress {
  BudgetProgress.fromJson(Json json)
    : limit = json['limit'] as String?,
      actual = json['actual'] as String,
      remaining = json['remaining'] as String?,
      percent = json['usage_percent'] as String?,
      status = json['status'] as String;

  final String actual, status;
  final String? limit, remaining, percent;
}

class BudgetSummary {
  BudgetSummary.fromJson(Json json)
    : month = json['month'] as String,
      revision = json['revision'] as int,
      approved = json['approved'] == null
          ? null
          : BudgetVersion.fromJson(json['approved'] as Json),
      draft = json['draft'] == null
          ? null
          : BudgetVersion.fromJson(json['draft'] as Json),
      total = BudgetProgress.fromJson(json['total'] as Json),
      categories = [
        for (final row in (json['categories'] as List).cast<Json>())
          (
            Category.snapshot(row['category'] as Json, 'EXPENSE'),
            BudgetProgress.fromJson(row['progress'] as Json),
          ),
      ];

  final String month;
  final int revision;
  final BudgetVersion? approved, draft;
  final BudgetProgress total;
  final List<(Category, BudgetProgress)> categories;
}

class ProposalForecast {
  ProposalForecast.fromJson(Json json)
    : basis = json['basis'] as String,
      method = json['method'] as String,
      expenseSource = json['expense_source'] as String?,
      asOf = DateTime.parse(json['as_of'] as String),
      actual = json['actual_expenses'] as String,
      remaining = json['remaining_expenses'] as String;

  final String basis, method, actual, remaining;
  final String? expenseSource;
  bool get knownExpensesOnly => expenseSource == 'CALENDAR';
  final DateTime asOf;
}

class BudgetProposal {
  BudgetProposal.fromJson(Json json)
    : month = json['month'] as String?,
      forecast = json['forecast'] == null
          ? null
          : ProposalForecast.fromJson(json['forecast'] as Json),
      total = json['available'] == true ? json['total_limit'] as String : null,
      explanation = json['explanation'] as String,
      limits = [
        for (final row in (json['limits'] as List).cast<Json>())
          (
            (row['category']['user_category_id'] ??
                    row['category']['system_code'])
                as String,
            row['amount'] as String,
          ),
      ];

  final String? month, total;
  final ProposalForecast? forecast;
  final String explanation;
  final List<(String, String)> limits;
}

class BudgetRecalculation {
  BudgetRecalculation.fromJson(Json json)
    : sourceId = json['source_id'] as String,
      proposalId = json['status'] == 'PROPOSED'
          ? json['proposal_id'] as String?
          : null,
      reason = json['reason'] as String?;
  final String sourceId;
  final String? proposalId, reason;
}
