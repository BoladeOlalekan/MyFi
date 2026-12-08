import '../../core/constants/carrier_constants.dart';
import '../../core/constants/network_constants.dart';
import '../../core/errors/mifi_exceptions.dart';
import '../../data/carriers/carrier_parser.dart';
import '../../data/repositories/balance_history_repository.dart';
import '../../data/repositories/mifi_repository.dart';
import '../entities/data_balance.dart';
import '../entities/mifi_profile.dart';
import '../entities/sms_message.dart';

/// Result returned from passive or active carrier balance synchronization.
class BalanceRefreshResult {
  const BalanceRefreshResult({
    this.balance,
    required this.carrierSms,
    required this.allSms,
    this.usedSmsFallback = false,
  });

  final DataBalance? balance;
  final List<SmsMessage> carrierSms;
  final List<SmsMessage> allSms;
  final bool usedSmsFallback;
}

/// Implements the Dual Carrier Balance Retrieval Strategy (Section 6.2):
///
/// 1. **Passive Mode (Default):** Inspects recent MiFi SMS inbox messages from
///    known carrier sender IDs and parses the latest balance notification.
/// 2. **Active Refresh (User-Triggered):** Sends the carrier's NCC Data USSD code
///    (MTN `*323*4#` with `*323#` fallback, Airtel/Glo `*323#`). If USSD is
///    unsupported or times out, automatically triggers the carrier SMS fallback
///    (MTN `2` -> `323`, Glo `INFO` -> `312`), waits up to 10s, and re-polls SMS.
/// 3. **Graceful Parsing Fallback:** Never crashes or discards unrecognized SMS/USSD
///    text; surfaces it with `isUnparsed: true`.
class RefreshCarrierBalance {
  RefreshCarrierBalance({
    required MiFiRepository mifiRepository,
    required CarrierParserRegistry parserRegistry,
    required BalanceHistoryRepository historyRepository,
    Duration? smsFallbackTimeout,
    Duration? smsFallbackPollInterval,
  })  : _mifiRepository = mifiRepository,
        _parserRegistry = parserRegistry,
        _historyRepository = historyRepository,
        _smsFallbackTimeout =
            smsFallbackTimeout ?? NetworkConstants.smsFallbackWaitTimeout,
        _smsFallbackPollInterval =
            smsFallbackPollInterval ?? NetworkConstants.smsFallbackPollInterval;

  final MiFiRepository _mifiRepository;
  final CarrierParserRegistry _parserRegistry;
  final BalanceHistoryRepository _historyRepository;
  final Duration _smsFallbackTimeout;
  final Duration _smsFallbackPollInterval;

  /// Passive mode: parses the newest balance notification already in the MiFi SMS inbox.
  Future<BalanceRefreshResult> syncPassive(
    MiFiProfile profile, {
    CarrierType? resolvedCarrier,
  }) async {
    final carrier = resolvedCarrier ?? profile.carrier;
    final parser = _parserRegistry.parserFor(carrier);
    final allSms = await _mifiRepository.fetchRecentSms(profile, count: 20);
    final carrierSms = allSms.where((m) => parser.matchesSender(m.sender)).toList();

    final balanceMsg = _pickBestBalanceSms(carrierSms, parser);
    DataBalance? saved;
    if (balanceMsg != null) {
      final parsed = parser.parse(
        profileId: profile.id,
        rawText: balanceMsg.body,
        source: BalanceSource.passiveSms,
        timestamp: balanceMsg.receivedAt,
      );
      saved = await _historyRepository.insertBalance(parsed);
    }

    return BalanceRefreshResult(
      balance: saved,
      carrierSms: carrierSms,
      allSms: allSms,
    );
  }

  /// Active refresh: USSD first -> secondary USSD -> carrier SMS fallback -> passive SMS.
  Future<BalanceRefreshResult> refreshActive(
    MiFiProfile profile, {
    CarrierType? resolvedCarrier,
  }) async {
    final carrier = resolvedCarrier ?? profile.carrier;
    final parser = _parserRegistry.parserFor(carrier);

    // Step 1: Attempt primary (and optional fallback) USSD code
    String? ussdReply;
    final primaryCode = carrier.primaryDataUssd;
    if (primaryCode != null) {
      try {
        ussdReply = await _mifiRepository.sendUssd(profile, primaryCode);
      } on MiFiAuthException {
        rethrow;
      } on MiFiException {
        final fallbackCode = carrier.fallbackDataUssd;
        if (fallbackCode != null) {
          try {
            ussdReply = await _mifiRepository.sendUssd(profile, fallbackCode);
          } on MiFiAuthException {
            rethrow;
          } on MiFiException {
            ussdReply = null;
          }
        }
      }
    }

    if (ussdReply != null && ussdReply.trim().isNotEmpty) {
      var parsed = parser.parse(
        profileId: profile.id,
        rawText: ussdReply,
        source: BalanceSource.activeUssd,
        timestamp: DateTime.now(),
      );

      // Optional best-effort airtime enrichment if data USSD didn't return Naira balance
      if (parsed.airtimeNaira == null && carrier.airtimeUssd != null) {
        try {
          final airtimeReply =
              await _mifiRepository.sendUssd(profile, carrier.airtimeUssd!);
          final airtimeParsed = parser.parse(
            profileId: profile.id,
            rawText: airtimeReply,
            source: BalanceSource.activeUssd,
          );
          if (airtimeParsed.airtimeNaira != null) {
            parsed = parsed.copyWith(
              airtimeNaira: airtimeParsed.airtimeNaira,
              isUnparsed: false,
            );
          }
        } catch (_) {
          // Best-effort; keep primary data balance
        }
      }

      final saved = await _historyRepository.insertBalance(parsed);
      List<SmsMessage> allSms = const [];
      try {
        allSms = await _mifiRepository.fetchRecentSms(profile, count: 20);
      } catch (_) {}

      return BalanceRefreshResult(
        balance: saved,
        carrierSms:
            allSms.where((m) => parser.matchesSender(m.sender)).toList(),
        allSms: allSms,
      );
    }

    // Step 2: Automatic SMS trigger fallback (MTN: "2" -> 323, Glo: "INFO" -> 312)
    final smsTrigger = carrier.smsBalanceTrigger;
    if (smsTrigger != null) {
      final baselineSms =
          await _mifiRepository.fetchRecentSms(profile, count: 10);
      final baselineIds = baselineSms.map((m) => m.id).toSet();

      await _mifiRepository.sendSms(
        profile,
        smsTrigger.recipient,
        smsTrigger.body,
      );

      final deadline = DateTime.now().add(_smsFallbackTimeout);
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(_smsFallbackPollInterval);
        final updatedSms =
            await _mifiRepository.fetchRecentSms(profile, count: 20);
        final freshCarrierMsgs = updatedSms
            .where(
              (m) =>
                  !baselineIds.contains(m.id) && parser.matchesSender(m.sender),
            )
            .toList();

        final picked = _pickBestBalanceSms(freshCarrierMsgs, parser);
        if (picked != null) {
          final parsed = parser.parse(
            profileId: profile.id,
            rawText: picked.body,
            source: BalanceSource.smsFallback,
            timestamp: picked.receivedAt,
          );
          final saved = await _historyRepository.insertBalance(parsed);
          return BalanceRefreshResult(
            balance: saved,
            carrierSms: updatedSms
                .where((m) => parser.matchesSender(m.sender))
                .toList(),
            allSms: updatedSms,
            usedSmsFallback: true,
          );
        }
      }
    }

    // Step 3: Graceful final fallback to passive SMS scraping
    final passive = await syncPassive(profile, resolvedCarrier: carrier);
    return BalanceRefreshResult(
      balance: passive.balance,
      carrierSms: passive.carrierSms,
      allSms: passive.allSms,
      usedSmsFallback: smsTrigger != null,
    );
  }

  SmsMessage? _pickBestBalanceSms(
    List<SmsMessage> messages,
    CarrierBalanceParser parser,
  ) {
    for (final msg in messages) {
      if (parser.looksLikeBalanceMessage(msg.body)) {
        return msg;
      }
    }
    return messages.isNotEmpty ? messages.first : null;
  }
}
