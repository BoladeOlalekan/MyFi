import 'package:flutter_test/flutter_test.dart';
import 'package:mymifi/core/utils/async_mutex.dart';
import 'package:mymifi/core/utils/formatters.dart';
import 'package:mymifi/domain/entities/mifi_credentials.dart';

void main() {
  group('TelemetryFormatters', () {
    test('formats bytes cleanly', () {
      expect(TelemetryFormatters.formatBytes(0), '0 B');
      expect(TelemetryFormatters.formatBytes(512), '512 B');
      expect(TelemetryFormatters.formatBytes(2048), '2 KB');
      expect(TelemetryFormatters.formatBytes(15 * 1024 * 1024), '15.0 MB');
      expect(
        TelemetryFormatters.formatBytes((2.5 * 1024 * 1024 * 1024).round()),
        '2.50 GB',
      );
    });

    test('formats data MB and Naira currency', () {
      expect(TelemetryFormatters.formatDataMb(450), '450 MB');
      expect(TelemetryFormatters.formatDataMb(12697.6), '12.40 GB');
      expect(TelemetryFormatters.formatNaira(1250.5), '₦1,250.50');
      expect(TelemetryFormatters.formatNaira(45.0), '₦45.00');
    });

    test('decodes and encodes ZTE UCS-2 hex strings', () {
      final encoded = TelemetryFormatters.encodeUcs2Hex('MTN Balance: 12.4GB');
      expect(
        TelemetryFormatters.decodeUcs2Hex(encoded),
        'MTN Balance: 12.4GB',
      );
      // Plain text passes through safely
      expect(
        TelemetryFormatters.decodeUcs2Hex('Your balance is 5GB'),
        'Your balance is 5GB',
      );
    });

    test('redacts passwords, cookies, and verification tokens', () {
      const xml =
          '<response><SesInfo>SessionID=secret123</SesInfo><TokInfo>tok_abc999</TokInfo><Password>myPass!</Password></response>';
      final redacted = TelemetryFormatters.redactSensitiveText(xml);
      expect(redacted, isNot(contains('secret123')));
      expect(redacted, isNot(contains('tok_abc999')));
      expect(redacted, isNot(contains('myPass!')));
      expect(redacted, contains('[REDACTED]'));
    });

    test('cleans Android quoted Wi-Fi SSIDs', () {
      expect(TelemetryFormatters.cleanSsid('"MTN_4G_MiFi_A1B2"'),
          'MTN_4G_MiFi_A1B2');
      expect(TelemetryFormatters.cleanSsid('<unknown ssid>'), '');
    });
  });

  group('MiFiCredentials security', () {
    test('never leaks password in toString()', () {
      const creds = MiFiCredentials(username: 'admin', password: 'SuperSecret123');
      expect(creds.toString(), isNot(contains('SuperSecret123')));
      expect(creds.toString(), contains('[REDACTED]'));
    });
  });

  group('AsyncMutex', () {
    test('serializes overlapping async tasks in strict FIFO order', () async {
      final mutex = AsyncMutex();
      final events = <String>[];

      final f1 = mutex.synchronized(() async {
        events.add('start-1');
        await Future<void>.delayed(const Duration(milliseconds: 30));
        events.add('end-1');
      });

      final f2 = mutex.synchronized(() async {
        events.add('start-2');
        await Future<void>.delayed(const Duration(milliseconds: 10));
        events.add('end-2');
      });

      final f3 = mutex.synchronized(() async {
        events.add('start-3');
        events.add('end-3');
      });

      await Future.wait([f1, f2, f3]);

      expect(events, [
        'start-1',
        'end-1',
        'start-2',
        'end-2',
        'start-3',
        'end-3',
      ]);
    });
  });
}
