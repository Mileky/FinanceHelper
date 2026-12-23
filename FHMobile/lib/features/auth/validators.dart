String? emailError(String? value) =>
    RegExp(r'^[^\s@]+@[^\s@]+$').hasMatch(value?.trim() ?? '')
    ? null
    : 'Введите адрес электронной почты';

String? codeError(String? value) =>
    RegExp(r'^[a-zA-Z0-9_-]{43}$').hasMatch(value?.trim() ?? '')
    ? null
    : 'Вставьте все 43 символа кода';

String? passwordError(String? value, {required bool creating}) {
  if (value == null || value.isEmpty) return 'Введите пароль';
  if (creating &&
      (value.runes.length < 15 ||
          value.runes.length > 128 ||
          value.trim().isEmpty)) {
    return 'Нужно от 15 до 128 символов, включая хотя бы один непробельный';
  }
  return null;
}
