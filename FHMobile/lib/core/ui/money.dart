import 'dart:convert';
import 'dart:math';

String commandKey() {
  final random = Random.secure();
  return base64UrlEncode(List.generate(24, (_) => random.nextInt(256)));
}

String isoDay(DateTime d) => d.toIso8601String().split('T').first;
String monthKey(DateTime day) => isoDay(day).substring(0, 7);
String localDay(DateTime d) => isoDay(d).split('-').reversed.join('.');

String? decimal(String input) {
  final value = input.trim().replaceAll(',', '.');
  final match = RegExp(r'^(-?)([0-9]{1,16})(?:\.([0-9]{1,2}))?$')
      .firstMatch(value);
  if (match == null) return null;
  final whole = match[2]!.replaceFirst(RegExp(r'^0+(?=[0-9])'), '');
  final fraction = (match[3] ?? '').padRight(2, '0');
  if (whole == '0' && fraction == '00') return '0.00';
  return '${match[1]}$whole.$fraction';
}

String rub(String value) {
  final parts = value.split('.');
  final whole = parts.first
      .replaceAll('-', '')
      .replaceAllMapped(RegExp(r'\d(?=(\d{3})+$)'), (m) => '${m[0]}\u00a0');
  final sign = value.startsWith('-') ? '−' : '';
  return '$sign$whole,${parts.last}\u00a0₽';
}

String previewBalance(String balance, String amount, bool expense) {
  return fromKopecks(
    kopecks(balance) + (expense ? -kopecks(amount) : kopecks(amount)),
  );
}

BigInt kopecks(String value) => BigInt.parse(value.replaceAll('.', ''));

String fromKopecks(BigInt amount) => _fromHundredths(amount);

String? percentageOf(BigInt part, BigInt total) {
  if (total <= BigInt.zero) return null;
  final basisPoints =
      (part.abs() * BigInt.from(10000) + total ~/ BigInt.two) ~/ total;
  return _fromHundredths(part.isNegative ? -basisPoints : basisPoints);
}

String _fromHundredths(BigInt result) {
  final digits = result.abs().toString().padLeft(3, '0');
  return '${result.isNegative ? '-' : ''}${digits.substring(0, digits.length - 2)}.${digits.substring(digits.length - 2)}';
}

String rubFromKopecks(BigInt amount) => rub(fromKopecks(amount));

String signedDifference(String value, String base) =>
    signedAmount(fromKopecks(kopecks(value) - kopecks(base)));

String signedAmount(String delta) =>
    delta == '0.00' || delta.startsWith('-') ? rub(delta) : '+${rub(delta)}';
