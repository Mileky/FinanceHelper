import 'errors.dart';
import 'models.dart';

final _money = RegExp(r'^-?(0|[1-9][0-9]{0,15})\.[0-9]{2}$');
final _token = RegExp(r'^[0-9a-f]{64}$');

String _text(Object? value) {
  if (value is String && value.trim().isNotEmpty) return value;
  throw const FormatException();
}

String moneyField(Object? value) {
  if (value is String && _money.hasMatch(value)) return value;
  throw const FormatException();
}

BigInt _units(String value) => BigInt.parse(value.replaceFirst('.', ''));

class BalanceChange {
  BalanceChange.fromJson(Json row)
    : id = _text(row['account_id']),
      before = moneyField(row['before']),
      change = moneyField(row['change']),
      after = moneyField(row['after']) {
    if (_units(before) + _units(change) != _units(after)) {
      throw const FormatException();
    }
  }

  final String id, before, change, after;
}

class NegativeBalance extends BalanceChange {
  NegativeBalance.fromJson(super.row)
    : name = _text(row['name']),
      super.fromJson() {
    if (!_units(change).isNegative || !_units(after).isNegative) {
      throw const FormatException();
    }
  }

  final String name;
}

class SavingReduction {
  SavingReduction.fromJson(Json row)
    : account = _text(row['account_id']),
      goal = row['goal_id'] == null ? null : _text(row['goal_id']),
      before = moneyField(row['before']),
      after = moneyField(row['after']),
      balance = moneyField(row['balance_after']) {
    if (_units(after).isNegative || _units(before) <= _units(after)) {
      throw const FormatException();
    }
  }

  final String account, before, after, balance;
  final String? goal;
}

class AlternativeAccount {
  AlternativeAccount.fromJson(Json row)
    : id = _text(row['account_id']),
      name = _text(row['name']),
      balance = moneyField(row['balance']);
  final String id, name, balance;
}

class BalanceReview {
  BalanceReview._(
    this.token,
    this.balances,
    this.reductions,
    this.alternatives,
  );
  final String token;
  final List<NegativeBalance> balances;
  final List<SavingReduction> reductions;
  final List<AlternativeAccount> alternatives;

  static BalanceReview? parse(ApiError error) {
    final data = error.details;
    final savings = error.code == 'ALLOCATION_CONFIRMATION_REQUIRED';
    if (error.status != 409 ||
        data == null ||
        (!savings && error.code != 'NEGATIVE_BALANCE_CONFIRMATION_REQUIRED')) {
      return null;
    }
    List<T> rows<T>(String key, T Function(Json) parse) {
      if (!data.containsKey(key)) return [];
      final list = data[key];
      if (list is! List || list.isEmpty) throw const FormatException();
      return list.cast<Json>().map(parse).toList();
    }

    try {
      final token = _text(data['confirmation_token']);
      if (!_token.hasMatch(token)) return null;
      final balances = rows('negative_balances', NegativeBalance.fromJson);
      final reductions = rows('reductions', SavingReduction.fromJson);
      final alternatives = rows(
        'alternative_accounts',
        AlternativeAccount.fromJson,
      );
      if (savings != reductions.isNotEmpty ||
          (balances.isEmpty && (!savings || alternatives.isNotEmpty))) {
        return null;
      }
      final results = {for (final b in balances) b.id: b.after};
      if (results.length != balances.length ||
          alternatives.any((a) => results.containsKey(a.id)) ||
          reductions.any(
            (r) =>
                results.containsKey(r.account) &&
                results[r.account] != r.balance,
          )) {
        return null;
      }
      return BalanceReview._(token, balances, reductions, alternatives);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }
}
