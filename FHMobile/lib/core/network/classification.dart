import 'models.dart';

class ClassificationRule {
  ClassificationRule.fromJson(Json json)
    : id = json['id'] as String,
      target = json['user_category_id'] as String,
      merchant = json['merchant'] as String,
      description = json['description'] as String,
      mcc = json['mcc'] as String,
      priority = json['priority'] as int,
      enabled = json['enabled'] as bool,
      revision = json['revision'] as int;

  final String id, target, merchant, description, mcc;
  final int revision, priority;
  final bool enabled;

  String get conditions => [
    if (merchant.isNotEmpty) merchant,
    if (description.isNotEmpty) '«$description»',
    if (mcc.isNotEmpty) 'MCC $mcc',
  ].join(' · ');
}

class CategorySuggestion {
  CategorySuggestion.fromJson(Json data, String kind)
    : source = data['source'] as String,
      category = data['category'] == null
          ? null
          : Category.snapshot(data['category'] as Json, kind),
      candidates = (data['candidate_category_ids'] as List? ?? const [])
          .cast<String>();
  final String source;
  final Category? category;
  final List<String> candidates;

  List<Category> choices(Iterable<Category> catalog, String kind) =>
      catalog.where((c) {
        if (c.archived || c.kind != kind) return false;
        return switch (source) {
          'RULE' => c.userId != null && c.id == category?.id,
          'REVIEW' => c.userId != null && candidates.contains(c.id),
          _ => false,
        };
      }).toList();
}
