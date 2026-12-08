import '../../core/constants/carrier_constants.dart';
import '../../core/constants/network_constants.dart';
import '../../core/errors/mifi_exceptions.dart';
import '../../core/utils/debug_logger.dart';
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
///    unsupported, times out, returns an unparsed menu, or returns `0 MB` on a
///    broadband SIM where the full bundle lives on the SMS trigger, automatically
///    checks fallback USSD and the carrier SMS trigger (MTN `2` -> `323`).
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
    final carrierSms =
        allSms.where((m) => parser.matchesSender(m.sender)).toList();

    MyFiLog.d(
      'Balance',
      'Passive SMS sync (${carrier.displayName}): total=${allSms.length} carrierMatched=${carrierSms.length}',
    );
    for (final m in carrierSms.take(3)) {
      MyFiLog.d(
        'Balance',
        '  SMS id=${m.id} sender="${m.sender}" at=${m.receivedAt.toIso8601String()} body="${_preview(m.body)}"',
      );
    }

    final balanceMsg = _pickBestBalanceSms(carrierSms, parser);
    DataBalance? saved;
    if (balanceMsg != null) {
      final parsed = parser.parse(
        profileId: profile.id,
        rawText: balanceMsg.body,
        source: BalanceSource.passiveSms,
        timestamp: balanceMsg.receivedAt,
      );
      MyFiLog.d(
        'Balance',
        'Passive SMS picked sender="${balanceMsg.sender}" parsed main=${parsed.mainDataMb}MB bonus=${parsed.bonusDataMb}MB airtime=${parsed.airtimeNaira} unparsed=${parsed.isUnparsed} | raw="${_preview(balanceMsg.body)}"',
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

    MyFiLog.d(
      'Balance',
      '=== Active balance refresh for ${carrier.displayName} (${profile.gatewayIp}) ===',
    );

    // Snapshot existing SMS IDs before dialing USSD so we can detect any
    // "More details via SMS." breakdown pushed by carriers like MTN Nigeria.
    Set<String> baselineSmsIds = const {};
    try {
      final baseline = await _mifiRepository.fetchRecentSms(profile, count: 10);
      baselineSmsIds = baseline.map((m) => m.id).toSet();
    } catch (_) {}

    // Step 1: Attempt primary (and fallback if primary fails, is unparsed, or returns 0 MB)
    DataBalance? bestUssdParsed;
    final primaryCode = carrier.primaryDataUssd;
    if (primaryCode != null) {
      final primaryParsed = await _tryUssdParse(
        profile: profile,
        code: primaryCode,
        parser: parser,
      );
      bestUssdParsed = primaryParsed;

      final shouldTryFallback = primaryParsed == null ||
          primaryParsed.isUnparsed ||
          (primaryParsed.mainDataMb != null && primaryParsed.mainDataMb! <= 0);
      final fallbackCode = carrier.fallbackDataUssd;
      if (shouldTryFallback && fallbackCode != null) {
        MyFiLog.d(
          'Balance',
          'Primary USSD $primaryCode returned ${primaryParsed == null ? "no reply" : "main=${primaryParsed.mainDataMb}MB unparsed=${primaryParsed.isUnparsed}"}; trying fallback $fallbackCode',
        );
        final fallbackParsed = await _tryUssdParse(
          profile: profile,
          code: fallbackCode,
          parser: parser,
        );
        if (_isBetterBalance(fallbackParsed, bestUssdParsed)) {
          bestUssdParsed = fallbackParsed;
        }
      }
    }

    // If USSD returned a clear positive data balance (or carrier has no SMS trigger),
    // finalize with optional airtime enrichment.
    final ussdHasPositiveData = bestUssdParsed != null &&
        !bestUssdParsed.isUnparsed &&
        (bestUssdParsed.mainDataMb ?? 0) > 0;

    if (bestUssdParsed != null &&
        (ussdHasPositiveData || carrier.smsBalanceTrigger == null)) {
      return _finalizeUssdBalance(
        profile: profile,
        carrier: carrier,
        parser: parser,
        parsed: bestUssdParsed,
        baselineSmsIds: baselineSmsIds,
      );
    }

    // Step 2: Automatic SMS trigger fallback (MTN: "2" -> 323, Glo: "INFO" -> 312)
    // Also runs when USSD returned 0 MB or an unparsed menu (common on MTN Broadband 4G MiFi SIMs).
    final smsTrigger = carrier.smsBalanceTrigger;
    if (smsTrigger != null) {
      MyFiLog.d(
        'Balance',
        'Triggering SMS balance check "${smsTrigger.body}" -> ${smsTrigger.recipient}',
      );
      try {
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
                    !baselineIds.contains(m.id) &&
                    parser.matchesSender(m.sender),
              )
              .toList();

          final picked = _pickBestBalanceSms(freshCarrierMsgs, parser);
          if (picked != null) {
            final smsParsed = parser.parse(
              profileId: profile.id,
              rawText: picked.body,
              source: BalanceSource.smsFallback,
              timestamp: picked.receivedAt,
            );
            MyFiLog.d(
              'Balance',
              'SMS fallback reply sender="${picked.sender}" main=${smsParsed.mainDataMb}MB bonus=${smsParsed.bonusDataMb}MB unparsed=${smsParsed.isUnparsed} | raw="${_preview(picked.body)}"',
            );
            final chosen =
                _isBetterBalance(smsParsed, bestUssdParsed) ? smsParsed : bestUssdParsed!;
            final saved = await _historyRepository.insertBalance(chosen);
            return BalanceRefreshResult(
              balance: saved,
              carrierSms: updatedSms
                  .where((m) => parser.matchesSender(m.sender))
                  .toList(),
              allSms: updatedSms,
              usedSmsFallback: chosen.source == BalanceSource.smsFallback,
            );
          }
        }
      } on MiFiAuthException {
        rethrow;
      } catch (e) {
        MyFiLog.d('Balance', 'SMS fallback error: $e');
      }
    }

    // If we got a valid (even 0 MB) USSD reply and SMS fallback didn't yield a better one, use USSD.
    if (bestUssdParsed != null && !bestUssdParsed.isUnparsed) {
      return _finalizeUssdBalance(
        profile: profile,
        carrier: carrier,
        parser: parser,
        parsed: bestUssdParsed,
        baselineSmsIds: baselineSmsIds,
      );
    }

    // Step 3: Graceful final fallback to passive SMS scraping
    final passive = await syncPassive(profile, resolvedCarrier: carrier);
    if (passive.balance != null) {
      return BalanceRefreshResult(
        balance: passive.balance,
        carrierSms: passive.carrierSms,
        allSms: passive.allSms,
        usedSmsFallback: smsTrigger != null,
      );
    }

    // Preserve unparsed USSD reply if nothing else existed
    if (bestUssdParsed != null) {
      final saved = await _historyRepository.insertBalance(bestUssdParsed);
      return BalanceRefreshResult(
        balance: saved,
        carrierSms: passive.carrierSms,
        allSms: passive.allSms,
      );
    }

    return BalanceRefreshResult(
      balance: null,
      carrierSms: passive.carrierSms,
      allSms: passive.allSms,
      usedSmsFallback: smsTrigger != null,
    );
  }

  Future<DataBalance?> _tryUssdParse({
    required MiFiProfile profile,
    required String code,
    required CarrierBalanceParser parser,
  }) async {
    try {
      MyFiLog.d('Balance', 'Dialing USSD $code ...');
      final reply = await _mifiRepository.sendUssd(profile, code);
      if (reply.trim().isEmpty) {
        MyFiLog.d('Balance', 'USSD $code returned empty text');
        return null;
      }
      final parsed = parser.parse(
        profileId: profile.id,
        rawText: reply,
        source: BalanceSource.activeUssd,
        timestamp: DateTime.now(),
      );
      MyFiLog.d(
        'Balance',
        'USSD $code reply -> main=${parsed.mainDataMb}MB bonus=${parsed.bonusDataMb}MB airtime=${parsed.airtimeNaira} unparsed=${parsed.isUnparsed} | raw="${_preview(reply)}"',
      );
      return parsed;
    } on MiFiAuthException {
      rethrow;
    } on MiFiException catch (e) {
      MyFiLog.d('Balance', 'USSD $code failed: ${e.userMessage} (${e.technicalDetail})');
      return null;
    }
  }

  Future<BalanceRefreshResult> _finalizeUssdBalance({
    required MiFiProfile profile,
    required CarrierType carrier,
    required CarrierBalanceParser parser,
    required DataBalance parsed,
    Set<String> baselineSmsIds = const {},
  }) async {
    var enriched = parsed;
    // Optional best-effort airtime enrichment if data USSD didn't return Naira balance
    if (enriched.airtimeNaira == null && carrier.airtimeUssd != null) {
      try {
        final airtimeReply =
            await _mifiRepository.sendUssd(profile, carrier.airtimeUssd!);
        final airtimeParsed = parser.parse(
          profileId: profile.id,
          rawText: airtimeReply,
          source: BalanceSource.activeUssd,
        );
        MyFiLog.d(
          'Balance',
          'Airtime USSD ${carrier.airtimeUssd} -> airtime=${airtimeParsed.airtimeNaira} | raw="${_preview(airtimeReply)}"',
        );
        if (airtimeParsed.airtimeNaira != null) {
          enriched = enriched.copyWith(
            airtimeNaira: airtimeParsed.airtimeNaira,
            isUnparsed: false,
          );
        }
      } catch (e) {
        MyFiLog.d('Balance', 'Airtime USSD skipped: $e');
      }
    }

    // Many Nigerian carriers (notably MTN *323*4# / *310#) return a truncated USSD summary
    // saying "More details via SMS." and immediately push the full multi-bundle breakdown
    // (including extra MiFi/Broadband offers & expiry dates) via SMS from 323.
    final expectsFollowUpSms = RegExp(
      r'more\s+details\s+via\s+sms|details\s+(?:sent\s+)?via\s+sms|check\s+(?:your\s+)?sms',
      caseSensitive: false,
    ).hasMatch(enriched.rawText);

    List<SmsMessage> allSms = const [];
    SmsMessage? detailedFollowUpSms;

    if (expectsFollowUpSms) {
      MyFiLog.d(
        'Balance',
        'USSD indicated "More details via SMS" — checking inbox for full breakdown...',
      );
      final followUpDeadline = DateTime.now().add(
        _smsFallbackTimeout < const Duration(seconds: 6)
            ? _smsFallbackTimeout
            : const Duration(seconds: 6),
      );
      for (var attempt = 0; attempt < 4; attempt++) {
        if (attempt > 0) {
          if (DateTime.now().isAfter(followUpDeadline)) break;
          await Future<void>.delayed(
            _smsFallbackPollInterval < const Duration(milliseconds: 1500)
                ? _smsFallbackPollInterval
                : const Duration(milliseconds: 1500),
          );
        }
        try {
          allSms = await _mifiRepository.fetchRecentSms(profile, count: 20);
          final freshCarrier = allSms
              .where(
                (m) =>
                    !baselineSmsIds.contains(m.id) &&
                    parser.matchesSender(m.sender),
              )
              .toList();
          final picked = _pickBestBalanceSms(freshCarrier, parser);
          if (picked != null) {
            detailedFollowUpSms = picked;
            break;
          }
        } catch (_) {
          break;
        }
      }
    } else {
      try {
        allSms = await _mifiRepository.fetchRecentSms(profile, count: 20);
      } catch (_) {}
    }

    final carrierSms =
        allSms.where((m) => parser.matchesSender(m.sender)).toList();

    for (final m in carrierSms.take(3)) {
      MyFiLog.d(
        'Balance',
        '  Inbox SMS id=${m.id} sender="${m.sender}" body="${_preview(m.body)}"',
      );
    }

    // If a detailed follow-up SMS arrived (or an existing recent carrier balance SMS
    // contains a richer multi-bundle breakdown than the truncated USSD summary), merge it!
    final candidateSms = detailedFollowUpSms ??
        (expectsFollowUpSms ? _pickBestBalanceSms(carrierSms, parser) : null);

    if (candidateSms != null) {
      final smsParsed = parser.parse(
        profileId: profile.id,
        rawText: candidateSms.body,
        source: BalanceSource.activeUssd,
        timestamp: candidateSms.receivedAt,
      );
      MyFiLog.d(
        'Balance',
        'Follow-up SMS parsed -> main=${smsParsed.mainDataMb}MB bonus=${smsParsed.bonusDataMb}MB expiry=${smsParsed.expiryLabel} | raw="${_preview(candidateSms.body)}"',
      );
      if (!smsParsed.isUnparsed &&
          (smsParsed.mainDataMb ?? 0) >= (enriched.mainDataMb ?? 0)) {
        enriched = smsParsed.copyWith(
          airtimeNaira: smsParsed.airtimeNaira ?? enriched.airtimeNaira,
          bonusDataMb: smsParsed.bonusDataMb ?? enriched.bonusDataMb,
          syncedAt: DateTime.now(),
        );
      }
    }

    final saved = await _historyRepository.insertBalance(enriched);
    return BalanceRefreshResult(
      balance: saved,
      carrierSms: carrierSms,
      allSms: allSms,
    );
  }

  /// Returns true when [candidate] is strictly more informative than [current].
  static bool _isBetterBalance(DataBalance? candidate, DataBalance? current) {
    if (candidate == null) return false;
    if (current == null) return true;
    final candMain = candidate.mainDataMb ?? -1;
    final currMain = current.mainDataMb ?? -1;
    if (candMain > 0 && currMain <= 0) return true;
    if (!candidate.isUnparsed && current.isUnparsed) return true;
    return false;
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

  static String _preview(String text) {
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return flat.length > 220 ? '${flat.substring(0, 220)}...' : flat;
  }
}
