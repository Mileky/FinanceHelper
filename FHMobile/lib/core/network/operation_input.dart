import 'models.dart';

class OperationInput {
  const OperationInput({
    required this.kind,
    required this.accountId,
    required this.day,
    required this.amount,
    required this.note,
    this.targetId,
    this.merchant = '',
    this.mcc = '',
    this.allocations = const [],
  });
  final String kind, accountId, day, amount, note, merchant, mcc;
  final String? targetId;
  final List<Allocation> allocations;

  bool _classificationChanged(Operation old) {
    if (allocations.length != old.allocations.length) return true;
    for (final (i, part) in allocations.indexed) {
      final previous = old.allocations[i];
      if (part.category.id != previous.category.id ||
          part.necessary != previous.necessary ||
          (allocations.length > 1 && part.amount != previous.amount)) {
        return true;
      }
    }
    return false;
  }

  Json toJson([Operation? old]) {
    final classified = kind == 'EXPENSE' || kind == 'INCOME';
    final originalDate = old?.date.toIso8601String().split('T').first;
    return {
      if (old != null) 'expected_revision': old.revision,
      if (old == null && kind != 'TRANSFER') 'kind': kind,
      if (accountId != old?.accountId) 'account_id': accountId,
      if (targetId != old?.targetId) 'target_account_id': targetId,
      if (day != originalDate) 'business_date': day,
      if (amount != old?.amount) 'amount': amount,
      if (note != (old?.note ?? '')) 'description': note,
      if (classified && merchant != (old?.merchant ?? '')) 'merchant': merchant,
      if (classified && mcc != (old?.mcc ?? '')) 'mcc': mcc,
      if (classified && (old == null || _classificationChanged(old)))
        if (kind == 'INCOME')
          'category': allocations.single.category.reference
        else
          'allocations': [for (final part in allocations) part.toJson()],
    };
  }
}
