import 'models.dart';

List<String> codes(Json data, String key) =>
    (data[key] as List? ?? const []).cast<String>();

class FundAllocation {
  FundAllocation.fromJson(Json j)
    : id = j['id'] as String,
      accountId = j['account_id'] as String,
      amount = j['amount'] as String;
  final String id, accountId, amount;
}

sealed class Fund {
  Fund.fromJson(Json j)
    : target = j['target_amount'] as String,
      allocated = j['allocated'] as String,
      missing = j['missing'] as String,
      priority = j['priority'] as int,
      revision = j['revision'] as int,
      allocations = rows(
        j,
        'allocations',
      ).map(FundAllocation.fromJson).toList();
  final String target, allocated, missing;
  final int priority, revision;
  final List<FundAllocation> allocations;
  String get name;
  bool get active;
  FundAllocation? forAccount(String id) =>
      allocations.where((a) => a.accountId == id).firstOrNull;
}

class Goal extends Fund {
  Goal.fromJson(super.j)
    : id = j['id'] as String,
      name = j['name'] as String,
      date = DateTime.parse(j['target_date'] as String),
      status = j['status'] as String,
      monthly = j['monthly_required'] as String,
      progress = j['progress_percent'] as String,
      overdue = j['overdue'] as bool,
      super.fromJson();
  final String id, status, monthly, progress;
  @override
  final String name;
  final DateTime date;
  final bool overdue;
  @override
  bool get active => status == 'ACTIVE';
  bool get archived => status == 'ARCHIVED';
}

class Reserve extends Fund {
  Reserve.fromJson(super.j)
    : active = j['enabled'] as bool,
      months = j['months_target'] as int,
      custom = j['custom_target_amount'] as String?,
      essential = j['essential_monthly'] as String,
      manual = j['basis'] == 'MANUAL',
      coverage = j['coverage_months'] as String?,
      freeCoverage = j['free_coverage_months'] as String?,
      super.fromJson();
  @override
  final bool active;
  final int months;
  final String essential;
  final String? custom, coverage, freeCoverage;
  final bool manual;
  @override
  String get name => 'Подушка безопасности';
}

enum PlanSave {
  draft('/plans/drafts'),
  proposal('/plans/proposals'),
  scenario('/scenarios');

  const PlanSave(this.path);
  final String path;
}

class PlanVersion {
  PlanVersion.fromJson(Json j)
    : id = j['id'] as String?,
      revision = j['revision'] as int,
      status = j['status'] as String,
      stale = j['stale'] as bool,
      created = DateTime.parse(j['created_at'] as String),
      calculator = j['calculator_version'] as String,
      parameters = j['parameters'] as Json,
      snapshot = j['snapshot'] as Json,
      result = j['result'] as Json;
  final String? id;
  final String status, calculator;
  final DateTime created;
  final int revision;
  final bool stale;
  final Json parameters, snapshot, result;
  Json get options => parameters['options'] as Json;
  Json get input => snapshot['input'] as Json;
  List<Json> get months => rows(result, 'months');
  List<Json> get goals => rows(result, 'goals');
  String get closing => result['closing'] as String;
  String get deficit => result['deficit'] as String;
  Json? get peakDeficitMonth => deficit == '0.00'
      ? null
      : months.where((m) => m['deficit'] == deficit).firstOrNull;
  int get horizon => options['horizon'] as int;
  String get name => parameters['name'] as String? ?? 'План на $horizon мес.';
  bool get approved => status == 'APPROVED';
  bool get canApprove => status == 'PROPOSED' && !stale && id != null;
  String goalName(String id) =>
      rows(input, 'goals').where((g) => g['id'] == id).firstOrNull?['name']
          as String? ??
      'Цель';
}
