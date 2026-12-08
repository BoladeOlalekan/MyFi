import 'package:flutter_test/flutter_test.dart';
import 'package:mymifi/core/constants/carrier_constants.dart';
import 'package:mymifi/core/errors/mifi_exceptions.dart';
import 'package:mymifi/core/security/secure_credential_store.dart';
import 'package:mymifi/data/carriers/carrier_parser.dart';
import 'package:mymifi/data/drivers/driver_detector.dart';
import 'package:mymifi/data/drivers/mifi_driver.dart';
import 'package:mymifi/data/repositories/balance_history_repository.dart';
import 'package:mymifi/data/repositories/local_database.dart';
import 'package:mymifi/data/repositories/mifi_repository.dart';
import 'package:mymifi/domain/entities/battery_info.dart';
import 'package:mymifi/domain/entities/connected_client.dart';
import 'package:mymifi/domain/entities/data_balance.dart';
import 'package:mymifi/domain/entities/mifi_credentials.dart';
import 'package:mymifi/domain/entities/mifi_profile.dart';
import 'package:mymifi/domain/entities/mifi_status.dart';
import 'package:mymifi/domain/entities/signal_info.dart';
import 'package:mymifi/domain/entities/sms_message.dart';
import 'package:mymifi/domain/usecases/refresh_carrier_balance.dart';

class _InMemoryCredStore implements CredentialStore {
  final Map<String, MiFiCredentials> _map = {};

  @override
  Future<void> deleteCredentials(String profileId) async =>
      _map.remove(profileId);

  @override
  Future<bool> hasCredentials(String profileId) async =>
      _map.containsKey(profileId);

  @override
  Future<MiFiCredentials?> readCredentials(String profileId) async =>
      _map[profileId];

  @override
  Future<void> saveCredentials(
    String profileId,
    MiFiCredentials credentials,
  ) async {
    _map[profileId] = credentials;
  }
}

class _InMemoryBalanceRepo extends BalanceHistoryRepository {
  _InMemoryBalanceRepo() : super(localDatabase: LocalDatabase());

  final List<DataBalance> stored = [];

  @override
  Future<DataBalance> insertBalance(DataBalance balance) async {
    final saved = balance.copyWith(id: stored.length + 1);
    stored.add(saved);
    return saved;
  }
}

class _FakeDriver implements MiFiDriver {
  _FakeDriver({
    this.ussdHandler,
    List<SmsMessage>? initialSms,
  }) : inbox = List<SmsMessage>.from(initialSms ?? []);

  final Future<String> Function(String code)? ussdHandler;
  final List<SmsMessage> inbox;
  final List<(String, String)> sentSms = [];
  final List<String> sentUssd = [];

  @override
  MiFiDriverType get driverType => MiFiDriverType.huaweiHiLink;

  @override
  Future<bool> probe(String gatewayIp) async => true;

  @override
  Future<MiFiStatus> fetchStatus(
    String gatewayIp, {
    MiFiCredentials? credentials,
  }) async {
    return MiFiStatus(
      battery: const BatteryInfo(
        percentage: 65,
        chargingState: BatteryChargingState.discharging,
      ),
      signal: const SignalInfo(
        bars: 4,
        networkGeneration: NetworkGeneration.fourG,
        detectedCarrier: CarrierType.mtn,
      ),
      connectedClientsCount: 1,
      sessionDownloadBytes: 1000,
      sessionUploadBytes: 200,
      fetchedAt: DateTime.now(),
    );
  }

  @override
  Future<bool> verifyCredentials(String gatewayIp, MiFiCredentials creds) async =>
      true;

  @override
  Future<List<ConnectedClient>> fetchConnectedClients(
    String gatewayIp,
    MiFiCredentials creds,
  ) async =>
      const [];

  @override
  Future<List<SmsMessage>> fetchRecentSms(
    String gatewayIp,
    MiFiCredentials creds, {
    int count = 20,
  }) async =>
      inbox.take(count).toList();

  @override
  Future<String> sendUssd(
    String gatewayIp,
    MiFiCredentials creds,
    String ussdCode,
  ) async {
    sentUssd.add(ussdCode);
    if (ussdHandler != null) return ussdHandler!(ussdCode);
    throw const UssdUnsupportedException();
  }

  @override
  Future<void> sendSms(
    String gatewayIp,
    MiFiCredentials creds,
    String recipient,
    String body,
  ) async {
    sentSms.add((recipient, body));
    inbox.insert(
      0,
      SmsMessage(
        id: 'reply-${sentSms.length}',
        sender: '323',
        body: 'Your Data Balance: 9.25GB Monthly Plan valid till 20/01/2027.',
        receivedAt: DateTime.now(),
      ),
    );
  }

  @override
  Future<void> logout(String gatewayIp) async {}

  @override
  Future<String> runDiagnosticProbe(String gatewayIp) async => 'ok';
}

void main() {
  final mtnProfile = MiFiProfile(
    id: 'p-mtn',
    name: 'MTN Huawei',
    ssid: 'MTN_MiFi',
    gatewayIp: '192.168.8.1',
    driverType: MiFiDriverType.huaweiHiLink,
    carrier: CarrierType.mtn,
    hasCredentials: true,
    createdAt: DateTime(2026, 12, 1),
  );

  group('RefreshCarrierBalance Dual Retrieval Strategy', () {
    test('uses primary USSD *323*4# and enriches airtime via *310#', () async {
      final driver = _FakeDriver(
        ussdHandler: (code) async {
          if (code == '*323*4#') {
            return 'Data Balance: 11.50GB Monthly Plan expires 19/01/2027.';
          }
          if (code == '*310#') {
            return 'Main Bal: N1,200.00.';
          }
          throw const UssdUnsupportedException();
        },
      );
      final credStore = _InMemoryCredStore();
      await credStore.saveCredentials(
        mtnProfile.id,
        const MiFiCredentials(password: 'admin'),
      );
      final history = _InMemoryBalanceRepo();

      final useCase = RefreshCarrierBalance(
        mifiRepository: MiFiRepository(
          driverDetector: DriverDetector(hardwareDrivers: [driver]),
          credentialStore: credStore,
        ),
        parserRegistry: CarrierParserRegistry(),
        historyRepository: history,
      );

      final result = await useCase.refreshActive(mtnProfile);

      expect(driver.sentUssd, ['*323*4#', '*310#']);
      expect(result.usedSmsFallback, isFalse);
      expect(result.balance?.mainDataMb, closeTo(11.50 * 1024, 0.1));
      expect(result.balance?.airtimeNaira, closeTo(1200.0, 0.01));
      expect(history.stored, hasLength(1));
    });

    test('automatically falls back to SMS trigger ("2" -> 323) when USSD is unsupported',
        () async {
      final driver = _FakeDriver(
        ussdHandler: (_) async => throw const UssdUnsupportedException(),
        initialSms: [
          SmsMessage(
            id: 'old-1',
            sender: 'MTN',
            body: 'Promo: Dial *555# for caller tunes!',
            receivedAt: DateTime.now().subtract(const Duration(hours: 2)),
          ),
        ],
      );
      final credStore = _InMemoryCredStore();
      await credStore.saveCredentials(
        mtnProfile.id,
        const MiFiCredentials(password: 'admin'),
      );
      final history = _InMemoryBalanceRepo();

      final useCase = RefreshCarrierBalance(
        mifiRepository: MiFiRepository(
          driverDetector: DriverDetector(hardwareDrivers: [driver]),
          credentialStore: credStore,
        ),
        parserRegistry: CarrierParserRegistry(),
        historyRepository: history,
        smsFallbackTimeout: const Duration(milliseconds: 200),
        smsFallbackPollInterval: const Duration(milliseconds: 10),
      );

      final result = await useCase.refreshActive(mtnProfile);

      expect(driver.sentUssd, ['*323*4#', '*323#']);
      expect(driver.sentSms, [('323', '2')]);
      expect(result.usedSmsFallback, isTrue);
      expect(result.balance?.source, BalanceSource.smsFallback);
      expect(result.balance?.mainDataMb, closeTo(9.25 * 1024, 0.1));
    });

    test('checks fallback USSD and SMS when primary *323*4# returns 0 MB on broadband SIM',
        () async {
      final driver = _FakeDriver(
        ussdHandler: (code) async {
          if (code == '*323*4#') return 'Your Data Balance: 0.00MB.';
          if (code == '*323#') return '1. Check Balance\n2. Buy Data';
          throw const UssdUnsupportedException();
        },
      );
      final credStore = _InMemoryCredStore();
      await credStore.saveCredentials(
        mtnProfile.id,
        const MiFiCredentials(password: 'admin'),
      );
      final history = _InMemoryBalanceRepo();

      final useCase = RefreshCarrierBalance(
        mifiRepository: MiFiRepository(
          driverDetector: DriverDetector(hardwareDrivers: [driver]),
          credentialStore: credStore,
        ),
        parserRegistry: CarrierParserRegistry(),
        historyRepository: history,
        smsFallbackTimeout: const Duration(milliseconds: 200),
        smsFallbackPollInterval: const Duration(milliseconds: 10),
      );

      final result = await useCase.refreshActive(mtnProfile);

      expect(driver.sentUssd, ['*323*4#', '*323#']);
      expect(driver.sentSms, [('323', '2')]);
      expect(result.usedSmsFallback, isTrue);
      expect(result.balance?.mainDataMb, closeTo(9.25 * 1024, 0.1));
    });

    test('merges full multi-bundle SMS breakdown when MTN USSD says "More details via SMS."',
        () async {
      late _FakeDriver driver;
      driver = _FakeDriver(
        ussdHandler: (code) async {
          if (code == '*323*4#') {
            // Simulate MTN pushing the full detailed breakdown via 323 SMS right after USSD
            driver.inbox.insert(
              0,
              SmsMessage(
                id: 'mtn-detail-1',
                sender: '323',
                body:
                    'Your balances:\n60GB Monthly Broadband Plan: 60.00GB valid till 07/01/2027\nMiFi Offer: 21.91GB valid till 07/01/2027\nData Bonus: 5GB',
                receivedAt: DateTime.now(),
              ),
            );
            return 'Your balances:\nData Bundle: 60GB\nData Bonus: 5GB\nMore details via SMS.';
          }
          if (code == '*310#') {
            return 'MTN Home MiFi Data Only main account: N0.00\nData Bundle: 60GB\nData Bonus: 5GB\nMore details via SMS.';
          }
          throw const UssdUnsupportedException();
        },
      );
      final credStore = _InMemoryCredStore();
      await credStore.saveCredentials(
        mtnProfile.id,
        const MiFiCredentials(password: 'admin'),
      );
      final history = _InMemoryBalanceRepo();

      final useCase = RefreshCarrierBalance(
        mifiRepository: MiFiRepository(
          driverDetector: DriverDetector(hardwareDrivers: [driver]),
          credentialStore: credStore,
        ),
        parserRegistry: CarrierParserRegistry(),
        historyRepository: history,
        smsFallbackTimeout: const Duration(milliseconds: 200),
        smsFallbackPollInterval: const Duration(milliseconds: 10),
      );

      final result = await useCase.refreshActive(mtnProfile);

      expect(result.balance?.mainDataMb, closeTo((60.0 + 21.91) * 1024, 0.5));
      expect(result.balance?.bonusDataMb, closeTo(5.0 * 1024, 0.5));
      expect(result.balance?.airtimeNaira, 0.0);
      expect(result.balance?.expiryLabel, '07/01/2027');
    });
  });
}
