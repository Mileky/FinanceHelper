import 'models.dart';

class UserProfile {
  UserProfile.fromJson(Json json)
    : email = json['email'] as String,
      verified = json['verified'] as bool,
      name = json['name'] as String,
      timezone = json['timezone'] as String,
      revision = json['revision'] as int;
  final String email, name, timezone;
  final bool verified;
  final int revision;
  String get zone => timezone.isEmpty ? 'UTC' : timezone;
}
