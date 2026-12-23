part of 'api.dart';

extension ProfileApi on FinanceApi {
  Future<UserProfile> profile() =>
      _read(_authorized('/me'), UserProfile.fromJson);

  Future<UserProfile> editProfile(
    UserProfile base, {
    required String name,
    required String timezone,
  }) => _read(
    _authorized(
      '/me',
      method: 'PATCH',
      body: {
        'expected_revision': base.revision,
        if (name.trim() != base.name) 'name': name.trim(),
        if (timezone != base.timezone) 'timezone': timezone,
      },
    ),
    UserProfile.fromJson,
  );

  Future<void> requestEmailChange(
    UserProfile base,
    String email,
    String password,
  ) => _authorized(
    '/me/email-change',
    method: 'POST',
    body: {
      'expected_revision': base.revision,
      'new_email': email.trim(),
      'current_password': password,
    },
  );

  Future<UserProfile> confirmEmailChange(String token) => _read(
    _authorized(
      '/me/email-change/confirm',
      method: 'POST',
      body: {'token': token.trim()},
    ),
    UserProfile.fromJson,
  );

  Future<void> changePassword(String current, String next) async {
    await _authorized(
      '/auth/password/change',
      method: 'POST',
      body: {'current_password': current, 'new_password': next},
    );
    await _forget(ExitReason.passwordChanged);
  }

  Future<void> deleteProfile(
    UserProfile base,
    String password, {
    required bool confirmed,
  }) async {
    if (!confirmed) throw const ApiError('VALIDATION_FAILED');
    await _authorized(
      '/me/delete',
      method: 'POST',
      body: {
        'expected_revision': base.revision,
        'current_password': password,
        'confirm': confirmed,
      },
    );
    await _forget(ExitReason.deleted);
  }
}
