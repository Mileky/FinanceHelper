import 'models.dart';

class HistoryFilter {
  const HistoryFilter({
    this.account,
    this.category,
    this.kind,
    this.from,
    this.to,
    this.necessary,
  });
  final Account? account;
  final Category? category;
  final String? kind;
  final DateTime? from, to;
  final bool? necessary;

  Map<String, String> get query => {
    'account_id': ?account?.id,
    'kind': ?kind,
    'from': ?from?.toIso8601String().split('T').first,
    'to': ?to?.toIso8601String().split('T').first,
    'necessity': ?necessary?.toString(),
    if (category != null)
      if (category!.userId != null)
        'user_category_id': category!.id
      else
        'system_code': category!.code,
  };
}
