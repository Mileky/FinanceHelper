import 'dart:typed_data';

import 'balance_review.dart';
import 'models.dart';

class StatementFile {
  const StatementFile(this.name, this.bytes);
  final String name;
  final Uint8List bytes;
  static const maxBytes = 20 * 1024 * 1024;
  bool get csv => name.toLowerCase().endsWith('.csv');
}

class ImportTemplate {
  ImportTemplate.fromJson(Json j)
    : id = j['id'] as String,
      name = j['name'] as String,
      revision = j['revision'] as int,
      format = j['format'] as String,
      options = j['options'] as Json,
      headers = (j['headers'] as List).cast<String>(),
      mapping = j['mapping'] as Json;
  final String name, id, format;
  final int revision;
  final List<String> headers;
  final Json options, mapping;
}

class Inspection {
  Inspection.fromJson(Json j)
    : format = j['file']['format'] as String,
      options = j['file']['options'] as Json,
      count = j['file']['row_count'] as int,
      sheets = (j['file']['sheets'] as List? ?? const []).cast<String>(),
      headers = (j['file']['headers'] as List? ?? const []).cast<String>(),
      templates = (j['templates'] as List? ?? const [])
          .cast<Json>()
          .map(ImportTemplate.fromJson)
          .toList();
  final String format;
  final Json options;
  final int count;
  final List<String> sheets, headers;
  final List<ImportTemplate> templates;
}

enum ImportDelivery { waiting, running, stopped }

class ImportBalance extends BalanceChange {
  ImportBalance.fromJson(super.row)
    : negative = row['negative'] as bool,
      reservedUsed = moneyField(row['reserved_used']),
      super.fromJson();

  final bool negative;
  final String reservedUsed;
}

class ImportImpact {
  ImportImpact.fromJson(Json j)
    : token = j['token'] as String?,
      accounts = (j['accounts'] as List)
          .cast<Json>()
          .map(ImportBalance.fromJson)
          .toList(),
      warnings = (j['warnings'] as List).cast<String>().toSet(),
      before = moneyField(j['before']),
      change = moneyField(j['change']),
      after = moneyField(j['after']),
      income = moneyField(j['income']),
      expenses = moneyField(j['expenses']),
      transfers = moneyField(j['transfers']),
      cashFlow = moneyField(j['cash_flow']) {
    if (token != null && !RegExp(r'^[0-9a-f]{64}$').hasMatch(token!)) {
      throw const FormatException();
    }
  }

  final String? token;
  final List<ImportBalance> accounts;
  final Set<String> warnings;
  final String before, change, after, income, expenses, transfers, cashFlow;
  bool get negative =>
      warnings.contains('NEGATIVE_BALANCE') || accounts.any((a) => a.negative);
  bool get reserved =>
      warnings.contains('RESERVED_FUNDS') ||
      accounts.any((a) => a.reservedUsed != '0.00');

  static ImportImpact? replacement(Json? details) {
    try {
      final result = ImportImpact.fromJson(details?['preview'] as Json);
      return result.token == null ? null : result;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }
}

class ImportBatch {
  ImportBatch.fromJson(Json j)
    : id = j['id'] as String,
      name = j['name'] as String,
      format = j['format'] as String,
      status = j['status'] as String,
      revision = j['revision'] as int,
      created = DateTime.parse(j['created_at'] as String),
      parameters = j['parameters'] as Json,
      counts = (j['counts'] as Json).cast<String, int>(),
      delivery = j['status'] != 'PROCESSING'
          ? null
          : switch (j['delivery']) {
              {'state': 'WAITING'} => ImportDelivery.waiting,
              {'state': 'RUNNING'} => ImportDelivery.running,
              {'state': 'STOPPED'} => ImportDelivery.stopped,
              _ => null,
            },
      deliveryReason = switch (j['delivery']) {
        {'state': 'STOPPED', 'reason': final String reason}
            when j['status'] == 'PROCESSING' =>
          reason,
        _ => null,
      },
      preview = j['preview'] == null
          ? null
          : ImportImpact.fromJson(j['preview'] as Json),
      previewChanged = j['preview_changed'] == true,
      actual = j['actual'] == null
          ? null
          : ImportImpact.fromJson(j['actual'] as Json),
      differences = (j['differences'] as List? ?? const []).cast<String>(),
      rebases = (j['rebases'] as List? ?? const []).cast<Json>();
  final String id, name, format, status;
  final DateTime created;
  final Json parameters;
  final int revision;
  final Map<String, int> counts;
  final ImportDelivery? delivery;
  final String? deliveryReason;
  bool get stalled => delivery == ImportDelivery.stopped;
  final ImportImpact? preview, actual;
  final bool previewChanged;
  final List<String> differences;
  final List<Json> rebases;
  String? get templateId => parameters['template_id'] as String?;
  bool get processing => status == 'PROCESSING';
  bool get editable => status == 'PREVIEW' || status == 'PARTIAL';
  int count(String key) => counts[key.toLowerCase()] ?? 0;
  int get done => count('created') + count('linked') + count('skipped');
  bool get canApprove =>
      editable && (count('ready') > 0 || done == count('total'));
}

class TransferOption {
  TransferOption.fromJson(Json data)
    : fromNumber = data['from_number'] as int,
      toNumber = data['to_number'] as int?,
      from = ImportBalance.fromJson(data['from'] as Json),
      to = ImportBalance.fromJson(data['to'] as Json),
      amount = moneyField(data['amount']),
      fee = moneyField(data['fee']),
      before = moneyField(data['before']),
      change = moneyField(data['change']),
      after = moneyField(data['after']);

  final int fromNumber;
  final int? toNumber;
  final ImportBalance from, to;
  final String amount, fee, before, change, after;

  int? counterpart(int number) => number == fromNumber
      ? toNumber
      : number == toNumber
      ? fromNumber
      : null;
}

class TransferReview {
  TransferReview.fromJson(Json data)
    : action = data['action'] as String,
      count = data['option_count'] as int,
      options = rows(data, 'options').map(TransferOption.fromJson).toList();

  final String action;
  final int count;
  final List<TransferOption> options;

  bool get canPair => action == 'CONFIRM_PAIR' || action == 'CHOOSE_PAIR';
}

class ImportRow {
  ImportRow.fromJson(Json j)
    : original = j['original'] as Json,
      decision = j['decision'] as Json,
      status = j['status'] as String,
      categorySource = j['category_source'] as String?,
      modelVersion = j['model_version'] as String?,
      candidates = (j['candidates'] as List? ?? const []).cast<Json>(),
      warnings = (j['warnings'] as List? ?? const []).cast<String>(),
      error = j['error'] as String?,
      reduction = j['reduction'] as Json?,
      transfer = j['transfer'] == null
          ? null
          : TransferReview.fromJson(j['transfer'] as Json),
      factId = j['fact_id'] as String?,
      edited = j['user_edited'] == true;
  final Json original, decision;
  final Json? reduction;
  final TransferReview? transfer;
  final String status;
  final bool edited;
  final String? categorySource, modelVersion, error, factId;
  final List<Json> candidates;
  final List<String> warnings;
  int get number => original['number'] as int;
  int? get pair => decision['pair_number'] as int?;
  String get amount => original['amount'] as String;
  String get direction => original['direction'] as String;
  String get kind => decision['kind'] as String? ?? direction;
  String? get cardId => decision['card_id'] as String?;
  int? get purchaseNumber => decision['purchase_number'] as int?;
  String? get accountId => decision['account_id'] as String?;
  DateTime? get day =>
      DateTime.tryParse((decision['date'] ?? original['date'] ?? '') as String);
  String? get categoryId =>
      (decision['category']?['user_category_id'] ??
              decision['category']?['system_code'])
          as String?;
  bool get modelHint =>
      categorySource == 'MODEL' &&
      (!edited || decision['action'] == 'NEEDS_FIX') &&
      direction == 'EXPENSE' &&
      (kind == 'EXPENSE' || kind == 'CARD_PURCHASE') &&
      decision['category']?['system_code'] != null &&
      decision['category']?['user_category_id'] == null;
  bool acceptsCategory(Category category) =>
      category.id == categoryId &&
      (categorySource != 'MODEL' || (modelHint && category.userId == null));
  List<String> get errors =>
      (original['errors'] as List? ?? const []).cast<String>();
  bool get canCorrect =>
      amount != '0.00' &&
      errors.every((e) => e == 'INVALID_ACCOUNT' || e == 'INVALID_DATE');
  bool get editable =>
      const {'READY', 'FAILED', 'NEEDS_REVIEW'}.contains(status);
  String get description => [
    original['merchant'],
    original['description'],
  ].whereType<String>().where((s) => s.isNotEmpty).toSet().join(' · ');
}

enum ImportCommand { approve, cancel, retry }
