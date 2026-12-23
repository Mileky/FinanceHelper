import 'models.dart';

enum LinkKind {
  recurrence('RECURRENCE', 'Регулярные платежи'),
  occurrence('OCCURRENCE', 'События календаря'),
  debt('DEBT', 'Долги и кредиты'),
  goal('GOAL', 'Финансовые цели'),
  reserve('RESERVE', 'Подушка безопасности'),
  batch('IMPORT_BATCH', 'Незавершённый импорт');

  const LinkKind(this.code, this.label);
  final String code, label;
}

class ArchiveDetails {
  const ArchiveDetails._(this.balance, this.groups, this.version);
  final String balance;
  final Map<LinkKind, List<String>> groups;
  final String? version;

  static ArchiveDetails? parse(Json? details) {
    final balance = details?['balance'];
    final links = details?['links'];
    final version = details?['links_version'];
    if (balance is! String ||
        !RegExp(r'^-?\d{1,16}\.\d{2}$').hasMatch(balance) ||
        links is! List) {
      return null;
    }
    if (balance == '0.00' && links.isNotEmpty) {
      if (version is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(version)) {
        return null;
      }
    } else if (version != null) {
      return null;
    }
    final groups = <LinkKind, List<String>>{};
    for (final item in links) {
      if (item is! Json) return null;
      final kind = LinkKind.values
          .where((k) => k.code == item['kind'])
          .firstOrNull;
      final ids = item['ids'];
      if (kind == null ||
          groups.containsKey(kind) ||
          ids is! List ||
          ids.isEmpty ||
          item['count'] != ids.length ||
          ids.toSet().length != ids.length ||
          ids.any(
            (id) => id is! String || !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id),
          )) {
        return null;
      }
      groups[kind] = ids.cast<String>();
    }
    return ArchiveDetails._(balance, groups, version as String?);
  }
}
