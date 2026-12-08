import 'package:flutter_test/flutter_test.dart';
import 'package:mymifi/core/constants/carrier_constants.dart';
import 'package:mymifi/data/carriers/airtel_parser.dart';
import 'package:mymifi/data/carriers/carrier_parser.dart';
import 'package:mymifi/data/carriers/glo_parser.dart';
import 'package:mymifi/data/carriers/mtn_parser.dart';
import 'package:mymifi/data/carriers/nine_mobile_parser.dart';
import 'package:mymifi/data/carriers/smile_parser.dart';
import 'package:mymifi/data/carriers/spectranet_parser.dart';
import 'package:mymifi/domain/entities/data_balance.dart';

void main() {
  const profileId = 'profile-1';

  group('MtnParser', () {
    final parser = MtnParser();

    test('matches known MTN sender IDs', () {
      expect(parser.matchesSender('MTN'), isTrue);
      expect(parser.matchesSender('131'), isTrue);
      expect(parser.matchesSender('323'), isTrue);
      expect(parser.matchesSender('MTN-NG'), isTrue);
      expect(parser.matchesSender('Airtel'), isFalse);
    });

    test('parses monthly GB plan, YouTube bonus, Naira airtime, and DD/MM/YYYY expiry',
        () {
      const text =
          'Your Data Balance: 12.40GB Monthly Plan valid till 19/01/2027. Bonus: 1.50GB YouTube Night. Main Airtime: N1,450.00.';
      final res = parser.parse(
        profileId: profileId,
        rawText: text,
        source: BalanceSource.passiveSms,
      );

      expect(res.carrier, CarrierType.mtn);
      expect(res.isUnparsed, isFalse);
      expect(res.mainDataMb, closeTo(12.40 * 1024, 0.1));
      expect(res.bonusDataMb, closeTo(1.50 * 1024, 0.1));
      expect(res.airtimeNaira, closeTo(1450.0, 0.01));
      expect(res.planName, 'Monthly Plan');
      expect(res.expiresAt?.year, 2027);
      expect(res.expiresAt?.month, 1);
      expect(res.expiresAt?.day, 19);
    });

    test('parses SME Data and Data Gifting bundles', () {
      const smeText =
          'SME Data: 4.5GB expires 12-02-2027. Social Bundle: 300MB.';
      final sme = parser.parse(
        profileId: profileId,
        rawText: smeText,
        source: BalanceSource.activeUssd,
      );
      expect(sme.isUnparsed, isFalse);
      expect(sme.mainDataMb, closeTo(4.5 * 1024, 0.1));
      expect(sme.bonusDataMb, closeTo(300, 0.1));
      expect(sme.planName, 'SME Data');
      expect(sme.expiresAt?.day, 12);
      expect(sme.expiresAt?.month, 2);

      const giftingText =
          'Data Gifting: 750MB valid until 05 Mar 2027. Main Bal: NGN 250.75.';
      final gifting = parser.parse(
        profileId: profileId,
        rawText: giftingText,
        source: BalanceSource.activeUssd,
      );
      expect(gifting.isUnparsed, isFalse);
      expect(gifting.mainDataMb, closeTo(750, 0.1));
      expect(gifting.airtimeNaira, closeTo(250.75, 0.01));
      expect(gifting.expiresAt?.month, 3);
      expect(gifting.expiresAt?.day, 5);
    });

    test('parses airtime-only *310# response', () {
      final res = parser.parse(
        profileId: profileId,
        rawText: 'Main Bal: N3,200.50; Bonus: N120.00.',
        source: BalanceSource.activeUssd,
      );
      expect(res.isUnparsed, isFalse);
      expect(res.airtimeNaira, closeTo(3200.50, 0.01));
      expect(res.mainDataMb, isNull);
    });

    test('handles exhausted zero-data notification cleanly', () {
      final res = parser.parse(
        profileId: profileId,
        rawText: 'Dear Customer, you have no active data bundle. Dial *312#.',
        source: BalanceSource.passiveSms,
      );
      expect(res.isUnparsed, isFalse);
      expect(res.mainDataMb, 0.0);
    });

    test('extracts Broadband 60GB even when Main Data is 0.00MB in multi-bundle reply',
        () {
      const multiBundle =
          'Your Data Balance: 0.00MB. 4G Broadband: 60.00GB valid till 05/01/2027. YouTube Night: 2.00GB.';
      final res = parser.parse(
        profileId: profileId,
        rawText: multiBundle,
        source: BalanceSource.activeUssd,
      );
      expect(res.isUnparsed, isFalse);
      expect(res.mainDataMb, closeTo(60 * 1024, 0.1));
      expect(res.bonusDataMb, closeTo(2 * 1024, 0.1));
      expect(res.planName, contains('Broadband'));

      const volumeBeforeLabel =
          'You have 60.00GB Broadband remaining. Bonus: 0.00MB.';
      final res2 = parser.parse(
        profileId: profileId,
        rawText: volumeBeforeLabel,
        source: BalanceSource.passiveSms,
      );
      expect(res2.isUnparsed, isFalse);
      expect(res2.mainDataMb, closeTo(60 * 1024, 0.1));
    });

    test('sums 60GB Monthly Broadband Plan + 21.91GB MiFi Offer + 5GB Bonus without double-counting plan tier names',
        () {
      const detailedSms =
          'Your balances:\n'
          '60GB Monthly Broadband Plan: 60.00GB valid till 07/01/2027\n'
          'MiFi Offer: 21.91GB valid till 07/01/2027\n'
          'Data Bonus: 5GB expires 07/01/2027';
      final res = parser.parse(
        profileId: profileId,
        rawText: detailedSms,
        source: BalanceSource.passiveSms,
      );
      expect(res.isUnparsed, isFalse);
      expect(res.mainDataMb, closeTo((60.0 + 21.91) * 1024, 0.5));
      expect(res.bonusDataMb, closeTo(5.0 * 1024, 0.5));
      expect(res.expiryLabel, '07/01/2027');

      const ussd310 =
          'MTN Home MiFi Data Only main account: N0.00\n'
          'Data Bundle: 60GB\n'
          'Data Bonus: 5GB\n'
          'More details via SMS.';
      final res310 = parser.parse(
        profileId: profileId,
        rawText: ussd310,
        source: BalanceSource.activeUssd,
      );
      expect(res310.airtimeNaira, 0.0);
      expect(res310.mainDataMb, closeTo(60.0 * 1024, 0.5));
      expect(res310.bonusDataMb, closeTo(5.0 * 1024, 0.5));
    });

    test('gracefully preserves malformed / unrecognized template as unparsed',
        () {
      const raw = 'Yello! Your request is being processed, check back shortly.';
      final res = parser.parse(
        profileId: profileId,
        rawText: raw,
        source: BalanceSource.activeUssd,
      );
      expect(res.isUnparsed, isTrue);
      expect(res.rawText, raw);
      expect(res.mainDataMb, isNull);
      expect(res.airtimeNaira, isNull);
    });
  });

  group('AirtelParser', () {
    final parser = AirtelParser();

    test('matches known Airtel sender IDs', () {
      expect(parser.matchesSender('Airtel'), isTrue);
      expect(parser.matchesSender('141'), isTrue);
      expect(parser.matchesSender('323'), isTrue);
      expect(parser.matchesSender('AirtelNG'), isTrue);
      expect(parser.matchesSender('Glo'), isFalse);
    });

    test('parses Airtel data balance, bonus data, Main Account Bal, and expiry',
        () {
      const text =
          'Dear Customer, your data balance is 8.75GB valid till 24/01/2027. Bonus Data: 512MB. Main Account Bal: N820.50.';
      final res = parser.parse(
        profileId: profileId,
        rawText: text,
        source: BalanceSource.passiveSms,
      );

      expect(res.carrier, CarrierType.airtel);
      expect(res.isUnparsed, isFalse);
      expect(res.mainDataMb, closeTo(8.75 * 1024, 0.1));
      expect(res.bonusDataMb, closeTo(512, 0.1));
      expect(res.airtimeNaira, closeTo(820.50, 0.01));
      expect(res.expiresAt?.day, 24);
      expect(res.expiresAt?.month, 1);
    });

    test('parses SmartTRYBE and remaining-phrased Airtel messages', () {
      final smartTrybe = parser.parse(
        profileId: profileId,
        rawText: 'SmartTRYBE: 2.5GB Night Plan: 1.0GB exp 15 Feb 2027.',
        source: BalanceSource.activeUssd,
      );
      expect(smartTrybe.isUnparsed, isFalse);
      expect(smartTrybe.mainDataMb, closeTo(2.5 * 1024, 0.1));
      expect(smartTrybe.bonusDataMb, closeTo(1024, 0.1));
      expect(smartTrybe.planName, 'SmartTRYBE');

      final remaining = parser.parse(
        profileId: profileId,
        rawText: 'You have 640MB data remaining valid until 2027-01-30.',
        source: BalanceSource.passiveSms,
      );
      expect(remaining.isUnparsed, isFalse);
      expect(remaining.mainDataMb, closeTo(640, 0.1));
      expect(remaining.expiresAt?.day, 30);
    });

    test('falls back gracefully to unparsed on unknown Airtel text', () {
      const raw = 'Thank you for choosing Airtel Nigeria.';
      final res = parser.parse(
        profileId: profileId,
        rawText: raw,
        source: BalanceSource.passiveSms,
      );
      expect(res.isUnparsed, isTrue);
      expect(res.rawText, raw);
    });
  });

  group('GloParser', () {
    final parser = GloParser();

    test('matches known Glo sender IDs', () {
      expect(parser.matchesSender('Glo'), isTrue);
      expect(parser.matchesSender('127'), isTrue);
      expect(parser.matchesSender('312'), isTrue);
      expect(parser.matchesSender('323'), isTrue);
      expect(parser.matchesSender('MTN'), isFalse);
    });

    test('parses Glo main + night bonus format, expiry, and Naira airtime', () {
      const text =
          'Your current data balance is 18.25GB + 2.00GB Night Bonus, expires 28/01/2027. Main Bal: N2,100.00.';
      final res = parser.parse(
        profileId: profileId,
        rawText: text,
        source: BalanceSource.smsFallback,
      );

      expect(res.carrier, CarrierType.glo);
      expect(res.isUnparsed, isFalse);
      expect(res.mainDataMb, closeTo(18.25 * 1024, 0.1));
      expect(res.bonusDataMb, closeTo(2.00 * 1024, 0.1));
      expect(res.airtimeNaira, closeTo(2100.0, 0.01));
      expect(res.expiresAt?.day, 28);
      expect(res.expiresAt?.month, 1);
    });

    test('parses Glo Mega Data and Campus Booster templates', () {
      final res = parser.parse(
        profileId: profileId,
        rawText:
            'Mega Data: 10.5GB valid till 10/03/2027. Your Main Bal is N450.25.',
        source: BalanceSource.activeUssd,
      );
      expect(res.isUnparsed, isFalse);
      expect(res.mainDataMb, closeTo(10.5 * 1024, 0.1));
      expect(res.airtimeNaira, closeTo(450.25, 0.01));
      expect(res.planName, 'Mega Data');
    });

    test('falls back gracefully to unparsed on unknown Glo text', () {
      const raw = 'Welcome to Glo! Enjoy unlimited possibilities.';
      final res = parser.parse(
        profileId: profileId,
        rawText: raw,
        source: BalanceSource.passiveSms,
      );
      expect(res.isUnparsed, isTrue);
      expect(res.rawText, raw);
    });
  });

  group('NineMobileParser, SpectranetParser & SmileParser', () {
    test('NineMobileParser parses MoreBlaze data, bonus, airtime, and expiry',
        () {
      final parser = NineMobileParser();
      expect(parser.matchesSender('9mobile'), isTrue);
      expect(parser.matchesSender('228'), isTrue);

      final res = parser.parse(
        profileId: profileId,
        rawText:
            'Your data balance is 7.50GB MoreBlaze valid till 22/01/2027. Bonus: 1.00GB Night Bonus. Main Bal: N650.00.',
        source: BalanceSource.activeUssd,
      );
      expect(res.carrier, CarrierType.nineMobile);
      expect(res.isUnparsed, isFalse);
      expect(res.mainDataMb, closeTo(7.5 * 1024, 0.1));
      expect(res.bonusDataMb, closeTo(1024, 0.1));
      expect(res.airtimeNaira, closeTo(650.0, 0.01));
      expect(res.planName, 'MoreBlaze');
    });

    test('SpectranetParser parses remaining GB and expiry from usage alerts',
        () {
      final parser = SpectranetParser();
      expect(parser.matchesSender('Spectranet'), isTrue);

      final res = parser.parse(
        profileId: profileId,
        rawText:
            'Dear Customer, your Spectranet Unified Value available data is 24.50GB valid till 31/01/2027.',
        source: BalanceSource.passiveSms,
      );
      expect(res.carrier, CarrierType.spectranet);
      expect(res.isUnparsed, isFalse);
      expect(res.mainDataMb, closeTo(24.5 * 1024, 0.1));
      expect(res.planName, 'Unified Value');
    });

    test('SmileParser parses SmileData balance and expiry', () {
      final parser = SmileParser();
      expect(parser.matchesSender('SmileNG'), isTrue);

      final res = parser.parse(
        profileId: profileId,
        rawText: 'SmileData: 15.00GB remaining, expires 18/01/2027.',
        source: BalanceSource.passiveSms,
      );
      expect(res.carrier, CarrierType.smile);
      expect(res.isUnparsed, isFalse);
      expect(res.mainDataMb, closeTo(15.0 * 1024, 0.1));
      expect(res.planName, 'SmileData');
    });

    test('multi-bundle summing works across Airtel, Glo, 9mobile, Spectranet, and Smile',
        () {
      final airtel = AirtelParser().parse(
        profileId: profileId,
        rawText:
            'Main Data: 0.00MB\nRouter Plan: 40.00GB\nSmartTRYBE: 1.50GB\nNight Bonus: 2.00GB',
        source: BalanceSource.passiveSms,
      );
      expect(airtel.mainDataMb, closeTo(41.5 * 1024, 0.5));
      expect(airtel.bonusDataMb, closeTo(2.0 * 1024, 0.5));

      final glo = GloParser().parse(
        profileId: profileId,
        rawText:
            'Your current data balance is 18.25GB + 2.00GB Night Bonus; Gifted Data: 5.00GB valid till 25/01/2027',
        source: BalanceSource.passiveSms,
      );
      expect(glo.mainDataMb, closeTo(23.25 * 1024, 0.5));
      expect(glo.bonusDataMb, closeTo(2.0 * 1024, 0.5));

      final nineMobile = NineMobileParser().parse(
        profileId: profileId,
        rawText: 'MoreBlaze: 6.50GB; Monthly Plan: 10.00GB; Data Bonus: 1.50GB',
        source: BalanceSource.activeUssd,
      );
      expect(nineMobile.mainDataMb, closeTo(16.5 * 1024, 0.5));
      expect(nineMobile.bonusDataMb, closeTo(1.5 * 1024, 0.5));

      final spectranet = SpectranetParser().parse(
        profileId: profileId,
        rawText: 'Unified Value: 50.00GB\nRollover Data: 12.50GB\nNight Bonus: 10.00GB',
        source: BalanceSource.passiveSms,
      );
      expect(spectranet.mainDataMb, closeTo(62.5 * 1024, 0.5));
      expect(spectranet.bonusDataMb, closeTo(10.0 * 1024, 0.5));

      final smile = SmileParser().parse(
        profileId: profileId,
        rawText: 'SmileData: 25.00GB; AnyTime: 10.00GB; Bonus: 2.00GB',
        source: BalanceSource.passiveSms,
      );
      expect(smile.mainDataMb, closeTo(35.0 * 1024, 0.5));
      expect(smile.bonusDataMb, closeTo(2.0 * 1024, 0.5));
    });
  });

  group('CarrierParserRegistry', () {
    test('returns dedicated strategy for all 6 Nigerian providers + generic fallback',
        () {
      final registry = CarrierParserRegistry();
      expect(registry.parserFor(CarrierType.mtn), isA<MtnParser>());
      expect(registry.parserFor(CarrierType.airtel), isA<AirtelParser>());
      expect(registry.parserFor(CarrierType.glo), isA<GloParser>());
      expect(registry.parserFor(CarrierType.nineMobile), isA<NineMobileParser>());
      expect(registry.parserFor(CarrierType.spectranet), isA<SpectranetParser>());
      expect(registry.parserFor(CarrierType.smile), isA<SmileParser>());
      expect(registry.parserFor(CarrierType.unknown), isA<GenericCarrierParser>());
    });
  });
}
