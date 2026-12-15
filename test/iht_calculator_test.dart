import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:undercroft/models/iht_plan.dart';
import 'package:undercroft/services/iht_calculator.dart';

/// The expected values throughout this file were taken from running `compute()`
/// in `site/iht-dashboard.html` — the reference implementation at the time —
/// over the same scenarios, never from hand arithmetic. That page has since been
/// retired, so these figures are the only record left of what the rules produce:
/// a failure here means the model changed, and it should be checked against the
/// legislation rather than against another implementation.
IhtAsset _asset(double value, [String name = 'x']) =>
    IhtAsset(id: 'a', name: name, value: value);

IhtOwner _owner(String name, String dateOfBirth, double ageAtDeath,
        [List<IhtAsset> pensions = const []]) =>
    IhtOwner(
      id: 'o-$name',
      name: name,
      dateOfBirth: dateOfBirth,
      ageAtDeath: ageAtDeath,
      pensions: [...pensions],
    );

/// Alice dies at 65 in 2015, Bob at 80 in 2025, with £1,010,000 of assets and a
/// £190,000 pension on the second to die.
IhtPlan _couple() {
  final plan = IhtPlan();
  plan.owners = [
    _owner('Alice', '1950-01-01', 65),
    _owner('Bob', '1945-01-01', 80, [_asset(190000, 'SIPP')]),
  ];
  plan.residences = [_asset(700000, 'Home')];
  plan.savings = [_asset(310000, 'Savings')];
  return plan;
}

void main() {
  group('dates', () {
    test('a death date is derived from the date of birth and the age', () {
      final death =
          IhtCalculator.deathDateFor(_owner('Solo', '1945-01-01', 80));
      expect(death, DateTime.utc(2025, 1, 1));
    });

    test('an incomplete owner has no death date', () {
      expect(IhtCalculator.deathDateFor(_owner('Solo', '', 80)), isNull);
      expect(
          IhtCalculator.deathDateFor(
              IhtOwner(id: 'o', dateOfBirth: '1945-01-01')),
          isNull);
    });

    test('a nonsense date is ignored rather than throwing', () {
      expect(IhtCalculator.parseIhtDate('not a date'), isNull);
      expect(IhtCalculator.parseIhtDate(''), isNull);
      expect(IhtCalculator.parseIhtDate('2025-13-01'), isNull);
    });

    test('taper relief steps down by whole years survived', () {
      final death = DateTime.utc(2025, 1, 1);
      expect(IhtCalculator.taperFor('2024-06-01', death).factor, 1);
      expect(IhtCalculator.taperFor('2022-01-01', death).factor, 0.8);
      expect(IhtCalculator.taperFor('2021-01-01', death).factor, 0.6);
      expect(IhtCalculator.taperFor('2020-01-01', death).factor, 0.4);
      expect(IhtCalculator.taperFor('2019-01-01', death).factor, 0.2);
      final exempt = IhtCalculator.taperFor('2017-01-01', death);
      expect(exempt.factor, 0);
      expect(exempt.exempt, isTrue);
    });
  });

  group('an untouched plan', () {
    test('shows no tax and the single nil-rate band', () {
      final result = IhtCalculator.compute(IhtPlan.fresh());
      expect(result.deathsCount, 0);
      expect(result.isLast, isFalse);
      expect(result.exemptToSpouse, isTrue);
      expect(result.assets, 0);
      expect(result.pensionValue, 0);
      expect(result.grossEstate, 0);
      expect(result.estateForIht, 0);
      expect(result.transferredNrb, 0);
      expect(result.nrbTotal, 325000);
      expect(result.rnrbTotal, 0);
      expect(result.bands, 325000);
      expect(result.taxable, 0);
      expect(result.iht, 0);
      expect(result.totalTax, 0);
    });
  });

  group('a couple', () {
    test('bands transfer and the pension is charged at the second death', () {
      final result = IhtCalculator.compute(_couple());
      expect(result.deathsCount, 2);
      expect(result.isLast, isTrue);
      expect(result.exemptToSpouse, isFalse);
      expect(result.deceased?.name, 'Bob');
      expect(result.survivor?.name, 'Alice');
      expect(result.assets, 1010000);
      expect(result.pensionValue, 190000);
      expect(result.grossEstate, 1200000);
      expect(result.estateForIht, 1200000);
      // Both bands transfer, because nothing of Alice's was charged at her death.
      expect(result.transferredNrb, 325000);
      expect(result.firstDeathChargeable, 0);
      expect(result.nrbTotal, 650000);
      expect(result.rnrbTotal, 350000);
      expect(result.bands, 1000000);
      expect(result.taxable, 200000);
      expect(result.iht, closeTo(80000, 0.01));
      expect(result.ageAtDeath, 80);
      // Drawn by the beneficiaries past 75, so income tax applies — less the
      // portion of the fund that has already borne inheritance tax.
      expect(result.pensionDrawn, 190000);
      expect(result.pensionTaxable, isTrue);
      expect(result.ihtOnPension, closeTo(12666.67, 0.01));
      expect(result.pensionTaxableIncome, closeTo(177333.33, 0.01));
      expect(result.pensionIncomeTax, closeTo(70933.33, 0.01));
      expect(result.totalTax, closeTo(150933.33, 0.01));
    });

    test('a pot left to a spouse is drawn when the last of them dies', () {
      // Bob dies last, so his pot comes out at his death whether it is
      // nominated or not — the spouse exemption has already run out. Marking it
      // changes nothing, which is what this pins.
      final plan = _couple();
      plan.owners[1].pensions.single.toBeneficiaries = true;
      final result = IhtCalculator.compute(plan);
      expect(result.iht, closeTo(80000, 0.01));
      expect(result.pensionIncomeTax, closeTo(70933.33, 0.01));
      expect(result.totalTax, closeTo(150933.33, 0.01));
    });

    test('a first pot nominated to the beneficiaries is drawn at the first death',
        () {
      // The page has one global switch for this; the app decides it pot by pot,
      // so this scenario has no page equivalent and the figures are worked from
      // the rules directly. Alice's £100,000 comes out at her death and is
      // charged there, which uses £100,000 of her band, so £225,000 of it
      // transfers rather than the full £325,000. Her pot is gone by Bob's death,
      // leaving only his £190,000 in the estate there.
      final plan = _couple();
      plan.owners[0].pensions = [_asset(100000, 'Alice SIPP')];
      plan.owners[0].pensions.single.toBeneficiaries = true;
      final result = IhtCalculator.compute(plan);
      expect(result.firstDeathChargeable, closeTo(100000, 0.01));
      expect(result.transferredNrb, closeTo(225000, 0.01));
      expect(result.nrbTotal, closeTo(550000, 0.01));
      expect(result.bands, closeTo(900000, 0.01));
      expect(result.pensionValue, closeTo(190000, 0.01));
      expect(result.taxable, closeTo(300000, 0.01));
      expect(result.iht, closeTo(120000, 0.01));
      expect(result.ihtOnPension, closeTo(19000, 0.01));
      expect(result.pensionIncomeTax, closeTo(68400, 0.01));
      expect(result.totalTax, closeTo(188400, 0.01));
    });

    test('pinned to the first death, everything passes to the survivor', () {
      final result = IhtCalculator.compute(_couple(), deathView: 'first');
      expect(result.isLast, isFalse);
      expect(result.exemptToSpouse, isTrue);
      expect(result.deceased?.name, 'Alice');
      expect(result.survivor?.name, 'Bob');
      expect(result.ageAtDeath, 65);
      // Bob's pension is not in play at Alice's death, so only the assets pass.
      expect(result.pensionValue, 0);
      expect(result.estateForIht, 0);
      expect(result.spouseExemptAmount, closeTo(1010000, 0.01));
      expect(result.iht, 0);
      expect(result.pensionIncomeTax, 0);
      expect(result.totalTax, 0);
    });

    test('a joint gift clocks each half to its own donor\'s death', () {
      final plan = _couple();
      plan.gifts = [
        IhtGift(
          id: 'g1',
          name: 'Joint gift',
          value: 400000,
          dateOfGift: '2012-01-01',
          owner: ihtOwnerJoint,
        ),
      ];
      final result = IhtCalculator.compute(plan);
      // Alice's half was given three years before her death — 80% of £200,000.
      // Bob's half was given thirteen years before his, so it is exempt.
      expect(result.firstDeathChargeable, closeTo(160000, 0.01));
      expect(result.transferredNrb, closeTo(165000, 0.01));
      expect(result.bands, closeTo(840000, 0.01));
      expect(result.taxable, closeTo(360000, 0.01));
      expect(result.iht, closeTo(144000, 0.01));
      expect(result.ihtOnPension, closeTo(22800, 0.01));
      expect(result.pensionIncomeTax, closeTo(66880, 0.01));
      expect(result.totalTax, closeTo(210880, 0.01));
    });
  });

  group('a single person', () {
    IhtPlan solo() {
      final plan = IhtPlan();
      plan.owners = [_owner('Solo', '1945-01-01', 80)];
      plan.residences = [_asset(300000, 'Home')];
      plan.savings = [_asset(500000, 'Savings')];
      return plan;
    }

    test('is charged normally, with no spouse to exempt the estate to', () {
      final result = IhtCalculator.compute(solo());
      expect(result.isLast, isFalse);
      // There is no surviving spouse, so the estate cannot pass exempt — the
      // bug this guards against showed £0 tax on a fully chargeable estate.
      expect(result.exemptToSpouse, isFalse);
      expect(result.survivor, isNull);
      expect(result.estateForIht, 800000);
      expect(result.nrbTotal, 325000);
      expect(result.rnrbTotal, 175000);
      expect(result.bands, 500000);
      expect(result.taxable, 300000);
      expect(result.iht, closeTo(120000, 0.01));
      expect(result.totalTax, closeTo(120000, 0.01));
    });

    test('a pension in the estate is charged and then relieved', () {
      final plan = solo();
      plan.owners = [
        _owner('Solo', '1945-01-01', 80, [_asset(190000, 'SIPP')]),
      ];
      final result = IhtCalculator.compute(plan);
      expect(result.estateForIht, 990000);
      expect(result.taxable, 490000);
      expect(result.iht, closeTo(196000, 0.01));
      expect(result.ageAtDeath, 80);
      expect(result.pensionTaxable, isTrue);
      expect(result.ihtOnPension, closeTo(37616.16, 0.01));
      expect(result.pensionIncomeTax, closeTo(60953.54, 0.01));
      expect(result.totalTax, closeTo(256953.54, 0.01));
    });

    test('a gift five years before death is tapered to 60%', () {
      final plan = IhtPlan();
      plan.owners = [_owner('Solo', '1940-06-01', 85)];
      plan.residences = [_asset(400000, 'Home')];
      plan.savings = [_asset(500000, 'Savings')];
      plan.gifts = [
        IhtGift(id: 'g1', value: 200000, dateOfGift: '2020-06-01'),
      ];
      final result = IhtCalculator.compute(plan);
      // Half of a joint gift falls at the other death, where there is no owner.
      expect(result.chargeableGifts, closeTo(60000, 0.01));
      expect(result.estateForIht, closeTo(960000, 0.01));
      expect(result.taxable, closeTo(460000, 0.01));
      expect(result.iht, closeTo(184000, 0.01));
    });

    test('the residence band tapers away above £2m', () {
      final plan = IhtPlan();
      plan.owners = [_owner('Solo', '1945-01-01', 80)];
      plan.residences = [_asset(1000000, 'Home')];
      plan.savings = [_asset(1500000, 'Investments')];
      final result = IhtCalculator.compute(plan);
      expect(result.estateForIht, 2500000);
      expect(result.nrbTotal, 325000);
      expect(result.rnrbTotal, 0);
      expect(result.bands, 325000);
      expect(result.taxable, 2175000);
      expect(result.iht, closeTo(870000, 0.01));
    });
  });

  group('the saved document', () {
    test('survives a round trip through JSON unchanged', () {
      final plan = _couple();
      plan.gifts = [
        IhtGift(id: 'g1', name: 'Cash', value: 50000, dateOfGift: '2021-01-01'),
      ];
      plan.liabilities = [_asset(15000, 'Card')];
      // The per-pot election for the beneficiaries has to survive the trip too,
      // or a saved plan would quietly move the pot back to the spouse.
      plan.owners[1].pensions.single.toBeneficiaries = true;

      final decoded =
          IhtPlan.fromJson(jsonDecode(jsonEncode(plan.toJson())) as Object);
      final before = IhtCalculator.compute(plan);
      final after = IhtCalculator.compute(decoded);

      expect(decoded.owners.length, 2);
      expect(decoded.owners[1].pensions.single.value, 190000);
      expect(decoded.owners[1].pensions.single.toBeneficiaries, isTrue);
      expect(decoded.gifts.single.name, 'Cash');
      expect(decoded.gifts.single.owner, ihtOwnerJoint);
      expect(decoded.liabilities.single.value, 15000);
      expect(after.iht, closeTo(before.iht, 0.01));
      expect(after.totalTax, closeTo(before.totalTax, 0.01));
    });

    test('is capped at two owners, because the model only handles a couple',
        () {
      final imported = IhtPlan.fromJson({
        'owners': [
          _owner('A', '1950-01-01', 80).toJson(),
          _owner('B', '1955-01-01', 80).toJson(),
          _owner('C', '1960-01-01', 80).toJson(),
        ],
      });
      expect(imported.owners.length, ihtMaxOwners);
      expect(imported.owners.map((o) => o.name), ['A', 'B']);
    });

    test('keeps a single owner, which is a valid plan', () {
      final imported = IhtPlan.fromJson({
        'owners': [_owner('A', '1950-01-01', 80).toJson()],
      });
      expect(imported.owners.length, 1);
    });

    test('falls back to a fresh plan when nothing usable is saved', () {
      final imported = IhtPlan.fromJson(null);
      expect(imported.owners.length, 2);
      expect(imported.residences.length, 1);
      expect(imported.settings.nrb, ihtDefaultNrb);
      expect(imported.settings.rnrb, ihtDefaultRnrb);
      expect(imported.settings.estateToSpouse, isTrue);
      expect(imported.settings.transferBands, isTrue);
    });

    test('reads amounts written by a person, not just by JSON', () {
      expect(ihtToAmount('£1,200,000'), 1200000);
      expect(ihtToAmount(325000.0), 325000);
      expect(ihtToAmount(''), isNull);
      expect(ihtToAmount(null), isNull);
      expect(ihtToAmount('nonsense'), isNull);
    });
  });

  test('money is formatted the way the page formats it', () {
    expect(ihtGbp(1200000), '£1,200,000');
    expect(ihtGbp(0), '£0');
    expect(ihtGbp(null), '£0');
    expect(ihtGbp(70933.33), '£70,933');
  });

  test('money typed into a field is grouped with thousands separators', () {
    expect(ihtGroup(0), '0');
    expect(ihtGroup(999), '999');
    expect(ihtGroup(1000), '1,000');
    expect(ihtGroup(1200000), '1,200,000');
    expect(ihtGroup(-4500), '-4,500');
  });

  test('a stored date is shown and read back the British way', () {
    expect(ihtUkDate('2025-01-01'), '01/01/2025');
    expect(ihtUkDate('1945-12-31'), '31/12/1945');
    expect(ihtIsoFromUk('01/01/2025'), '2025-01-01');
    expect(ihtIsoFromUk('31/12/1945'), '1945-12-31');
    // A real date kept only as digits still lands on the right day.
    expect(ihtIsoFromUk('5/3/2020'), '2020-03-05');
  });

  test('a date that cannot exist is refused rather than rounded', () {
    expect(ihtIsoFromUk('31/04/2025'), isNull);
    expect(ihtIsoFromUk('29/02/2023'), isNull);
    expect(ihtIsoFromUk('01/13/2025'), isNull);
    expect(ihtIsoFromUk('1/1/25'), isNull);
    expect(ihtIsoFromUk('half past four'), isNull);
    expect(ihtIsoFromUk(''), isNull);
  });

  group('seeding the owners', () {
    test('blank names are filled from the identity records, in order', () {
      final plan = IhtPlan.fresh();
      ihtSeedOwnerNames(plan, ['Kieren Pound', 'Brenda Pound']);
      expect(
        plan.owners.map((owner) => owner.name).toList(),
        ['Kieren Pound', 'Brenda Pound'],
      );
    });

    test('a name already entered is never overwritten', () {
      final plan = IhtPlan.fresh();
      plan.owners[0].name = 'Typed By Hand';
      ihtSeedOwnerNames(plan, ['Kieren Pound', 'Brenda Pound']);
      expect(plan.owners[0].name, 'Typed By Hand');
      expect(plan.owners[1].name, 'Brenda Pound');
    });

    test('a blank record, or a missing one, leaves that owner alone', () {
      final oneRecord = IhtPlan.fresh();
      ihtSeedOwnerNames(oneRecord, ['Kieren Pound']);
      expect(oneRecord.owners[0].name, 'Kieren Pound');
      expect(oneRecord.owners[1].name, isEmpty);

      final blankFirst = IhtPlan.fresh();
      ihtSeedOwnerNames(blankFirst, ['   ', 'Brenda Pound']);
      expect(blankFirst.owners[0].name, isEmpty);
      expect(blankFirst.owners[1].name, 'Brenda Pound');
    });
  });
}
