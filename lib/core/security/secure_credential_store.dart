import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../domain/entities/mifi_credentials.dart';

/// Encrypted Android Keystore credential storage wrapper (NFR-01).
///
/// Uses `flutter_secure_storage` v10+ default Android RSA OAEP + AES-GCM ciphers
/// with `migrateWithBackup: true`. Passwords are never persisted in SharedPreferences,
/// SQLite, or written to diagnostic logs.
abstract class CredentialStore {
  Future<void> saveCredentials(String profileId, MiFiCredentials credentials);
  Future<MiFiCredentials?> readCredentials(String profileId);
  Future<void> deleteCredentials(String profileId);
  Future<bool> hasCredentials(String profileId);
}

class SecureCredentialStore implements CredentialStore {
  SecureCredentialStore({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(
                migrateOnAlgorithmChange: true,
                migrateWithBackup: true,
              ),
            );

  final FlutterSecureStorage _storage;

  static String _userKey(String profileId) => 'mymifi_cred_user_$profileId';
  static String _passKey(String profileId) => 'mymifi_cred_pass_$profileId';

  @override
  Future<void> saveCredentials(
    String profileId,
    MiFiCredentials credentials,
  ) async {
    await _storage.write(key: _userKey(profileId), value: credentials.username);
    await _storage.write(key: _passKey(profileId), value: credentials.password);
  }

  @override
  Future<MiFiCredentials?> readCredentials(String profileId) async {
    final password = await _storage.read(key: _passKey(profileId));
    if (password == null || password.isEmpty) return null;
    final username = await _storage.read(key: _userKey(profileId)) ?? 'admin';
    return MiFiCredentials(username: username, password: password);
  }

  @override
  Future<void> deleteCredentials(String profileId) async {
    await _storage.delete(key: _userKey(profileId));
    await _storage.delete(key: _passKey(profileId));
  }

  @override
  Future<bool> hasCredentials(String profileId) async {
    final pass = await _storage.read(key: _passKey(profileId));
    return pass != null && pass.isNotEmpty;
  }
}
