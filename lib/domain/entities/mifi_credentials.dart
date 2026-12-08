/// Ephemeral in-memory MiFi router admin credentials.
///
/// SECURITY: [toString] is explicitly overridden so passwords can never leak
/// into logs, debug prints, or diagnostic reports.
class MiFiCredentials {
  const MiFiCredentials({
    this.username = 'admin',
    required this.password,
  });

  final String username;
  final String password;

  bool get isEmpty => password.isEmpty;

  @override
  String toString() => 'MiFiCredentials(username: $username, password: [REDACTED])';
}
