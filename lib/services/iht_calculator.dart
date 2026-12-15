import 'dart:math' as math;

import '../models/iht_plan.dart';

/// The inheritance-tax and pension income-tax model.
///
/// This began as a direct port of `compute()` in `site/iht-dashboard.html` and
/// is now the only copy of the rules: that page was retired once the app's own
/// modeller was published at `iht.undercroftvault.com`, so there is no second
/// implementation left to keep in step. It has no Flutter dependency at all,
/// which is what makes it testable and what makes it safe on the web build.
///
/// The rules it models are the April 2027 regime: unused defined-contribution
/// pensions count in the estate, the nil-rate band is £325,000 and the residence
/// nil-rate band £175,000, both transferable between spouses, 40% above the
/// bands, and an unlimited spouse exemption on the first death. Where a pension
/// has already borne inheritance tax, that portion is not charged to income tax
/// as well (s.567B ITEPA 2003, Finance Act 2026).
class IhtCalculator {
  const IhtCalculator._();

  /// Works out the outcome at one death.
  ///
  /// [deathView] pins which death is being priced: `'first'` or `'second'`.
  /// Null follows the order the death dates imply.
  static IhtResult compute(IhtPlan plan, {String? deathView}) {
    final settings = plan.settings;

    // The order of deaths follows from the dates: the later death is the
    // second, the earlier one the first. With only one date set, that death is
    // the first and the other owner is still alive.
    final deaths = <_Death>[];
    for (var i = 0; i < plan.owners.length; i++) {
      final date = deathDateFor(plan.owners[i]);
      if (date != null) deaths.add(_Death(i, date));
    }
    deaths.sort((a, b) => a.date.compareTo(b.date));

    var isLast = deaths.length >= 2;
    var deceasedIdx = deaths.isNotEmpty ? deaths.last.index : 0;
    if (deathView == 'first' && deaths.isNotEmpty) {
      isLast = false;
      deceasedIdx = deaths.first.index;
    } else if (deathView == 'second' && deaths.length >= 2) {
      isLast = true;
      deceasedIdx = deaths.last.index;
    }

    final deceased =
        deceasedIdx >= 0 && deceasedIdx < plan.owners.length
            ? plan.owners[deceasedIdx]
            : null;
    // The other owner. While the first death is being modelled this is the
    // survivor; while the second is, it is the one who died first. It is the
    // same index either way, and the blocks below name it for what they ask.
    final otherIdx = deceasedIdx == 0 ? 1 : 0;
    final survivor =
        otherIdx < plan.owners.length ? plan.owners[otherIdx] : null;

    final assets = plan.assetTotal;
    final totalPensions = plan.pensionTotal;
    final deceasedPension = deceased?.pensionTotal ?? 0;
    // The pots this owner nominated to the beneficiaries, which are drawn when
    // they die rather than passing across to a spouse.
    final deceasedNominated = deceased?.nominatedTotal ?? 0;
    // Which pots are drawn, and when, is decided pot by pot: one nominated to
    // the beneficiaries comes out at its owner's death, one left to the spouse
    // passes across untaxed and only comes out when the second spouse dies.
    // So the pots the first to die nominated out are gone by the second death,
    // and they are also what the first death was charged on.
    final double drawnByFirstDeath = isLast ? (survivor?.nominatedTotal ?? 0) : 0;

    final pensionValue = isLast
        ? math.max(0.0, totalPensions - drawnByFirstDeath)
        : deceasedPension;
    final liabilities = plan.liabilityTotal;

    final deathDate = deceased == null ? null : deathDateFor(deceased);
    final ownerDeaths = plan.owners.map(deathDateFor).toList();

    final giftLines = <IhtGiftLine>[];
    for (final gift in plan.gifts) {
      final value = gift.value ?? 0;
      final owner = (gift.owner == ihtOwnerOne || gift.owner == ihtOwnerTwo)
          ? gift.owner
          : ihtOwnerJoint;
      // A joint gift is each spouse giving half, so each half runs its own
      // seven-year clock to that spouse's death. A single-owner gift clocks to
      // that owner.
      final shares = owner == ihtOwnerJoint
          ? const [_Share(0, 0.5), _Share(1, 0.5)]
          : [_Share(owner == ihtOwnerOne ? 0 : 1, 1.0)];

      final halves = <IhtGiftHalf>[];
      for (final share in shares) {
        // A joint gift on a one-owner plan still has a second, ownerless half.
        // The page reads past the end of its owner list and gets `undefined`,
        // which `taperFor` treats as "no death date yet"; mirror that rather
        // than throwing.
        final donorDeath =
            share.index < ownerDeaths.length ? ownerDeaths[share.index] : null;
        final taper = taperFor(gift.dateOfGift, donorDeath);
        final ownerPlan = share.index < plan.owners.length
            ? plan.owners[share.index]
            : null;
        final ownerName = (ownerPlan != null && ownerPlan.name.isNotEmpty)
            ? ownerPlan.name
            : 'Owner ${share.index + 1}';
        halves.add(IhtGiftHalf(
          ownerIndex: share.index,
          ownerName: ownerName,
          share: share.share,
          value: value * share.share,
          years: taper.years,
          factor: taper.factor,
          exempt: taper.exempt,
          countable: value * share.share * taper.factor,
        ));
      }

      // Only the donor whose death we are modelling is charged at this death;
      // the other half of a joint gift falls at the other death.
      giftLines.add(IhtGiftLine(
        name: gift.name.isEmpty ? 'Gift' : gift.name,
        owner: owner,
        value: value,
        halves: halves,
        atThisDeath:
            halves.where((half) => half.ownerIndex == deceasedIdx).toList(),
      ));
    }

    final chargeableGifts = giftLines.fold<double>(
      0,
      (total, line) =>
          total +
          line.atThisDeath.fold<double>(0, (sum, half) => sum + half.countable),
    );

    final grossEstate = assets + pensionValue;
    final netEstate = grossEstate - liabilities;

    // The spouse exemption only applies where there is actually a surviving
    // spouse. A single-person plan has no spouse to exempt to, so its estate is
    // charged normally.
    final exemptToSpouse =
        !isLast && settings.estateToSpouse && survivor != null;

    // A failed PET is charged at the donor's own death, where it also uses up
    // that donor's nil-rate band. So a gift — or a pension paid out to the
    // beneficiaries — made by the first to die consumes band that would
    // otherwise transfer to the survivor: less band transfers, and the tax
    // element lands on the second death.
    final firstDeathGifts = isLast
        ? giftLines.fold<double>(
            0,
            (total, line) =>
                total +
                line.halves
                    .where((half) => half.ownerIndex == otherIdx)
                    .fold<double>(0, (sum, half) => sum + half.countable),
          )
        : 0.0;
    // Only the pots the first to die actually nominated out were drawn then; the
    // rest passed to the survivor, so they left no charge behind to eat into the
    // band that transfers.
    final double firstDeathPension = drawnByFirstDeath;
    final firstDeathChargeable = firstDeathGifts + firstDeathPension;
    final transferBands = isLast && settings.transferBands;
    final transferredNrb = transferBands
        ? math.max(0.0, settings.nrb - firstDeathChargeable)
        : 0.0;

    final nrbTotal = settings.nrb + transferredNrb;
    final hasHome = plan.residences.any((r) => (r.value ?? 0) > 0);
    var rnrbTotal = (hasHome && !exemptToSpouse)
        ? settings.rnrb * (transferBands ? 2 : 1)
        : 0.0;
    // On a first death the estate passes to the spouse, except any pot
    // nominated out to the beneficiaries — that part comes out here and is
    // charged at this death.
    final chargeableEstate = exemptToSpouse ? deceasedNominated : netEstate;
    final spouseExemptAmount =
        exemptToSpouse ? netEstate - chargeableEstate : 0.0;
    final estateForIht = chargeableEstate + chargeableGifts;
    if (rnrbTotal != 0 && estateForIht > ihtRnrbTaperThreshold) {
      rnrbTotal = math.max(
          0.0, rnrbTotal - (estateForIht - ihtRnrbTaperThreshold) / 2);
    }
    final bands = nrbTotal + rnrbTotal;

    final taxable = math.max(0.0, estateForIht - bands);
    final iht = taxable * settings.ihtRate / 100;

    final ageAtDeath = deceased?.ageAtDeath;
    // Income tax only bites on what is actually drawn by the beneficiaries —
    // not on what passes to the spouse.
    final pensionDrawn = exemptToSpouse ? deceasedNominated : pensionValue;
    final pensionTaxable = pensionDrawn > 0 &&
        ageAtDeath != null &&
        ageAtDeath >= settings.pensionIncomeTaxAge;
    // Double-taxation relief: where the pension has borne inheritance tax, that
    // portion of the drawn pension is not charged to income tax as well. The tax
    // is apportioned by the fund's share of the chargeable estate, which is the
    // method used in the published worked examples.
    final ihtOnPension = (pensionTaxable && estateForIht > 0)
        ? iht * math.min(1, pensionValue / estateForIht)
        : 0.0;
    final pensionTaxableIncome = math.max(0.0, pensionDrawn - ihtOnPension);
    final pensionIncomeTax = pensionTaxable
        ? pensionTaxableIncome * settings.beneficiaryTaxRate / 100
        : 0.0;
    final totalTax = iht + pensionIncomeTax;

    return IhtResult(
      deceased: deceased,
      survivor: survivor,
      isLast: isLast,
      deathsCount: deaths.length,
      exemptToSpouse: exemptToSpouse,
      assets: assets,
      pensionValue: pensionValue,
      liabilities: liabilities,
      pensionDrawn: pensionDrawn,
      spouseExemptAmount: spouseExemptAmount,
      chargeableGifts: chargeableGifts,
      giftLines: giftLines,
      deathDate: deathDate,
      grossEstate: grossEstate,
      netEstate: netEstate,
      estateForIht: estateForIht,
      transferredNrb: transferredNrb,
      firstDeathChargeable: firstDeathChargeable,
      nrbTotal: nrbTotal,
      rnrbTotal: rnrbTotal,
      bands: bands,
      taxable: taxable,
      iht: iht,
      ageAtDeath: ageAtDeath,
      pensionTaxable: pensionTaxable,
      ihtOnPension: ihtOnPension,
      pensionTaxableIncome: pensionTaxableIncome,
      pensionIncomeTax: pensionIncomeTax,
      totalTax: totalTax,
    );
  }

  /// The death date implied by a date of birth and an age at death.
  ///
  /// Worked in UTC so the arithmetic matches the web page, which parses
  /// `yyyy-MM-dd` as UTC midnight. Doing it in local time would move each date
  /// by an hour across a daylight-saving boundary, which is enough to tip a
  /// taper band one year either way.
  static DateTime? deathDateFor(IhtOwner owner) {
    final birth = parseIhtDate(owner.dateOfBirth);
    if (birth == null || owner.ageAtDeath == null) return null;
    final years = owner.ageAtDeath!.round();
    // Dart normalises an overflowing day the same way JavaScript's setFullYear
    // does, so 29 February in a non-leap year becomes 1 March in both.
    return DateTime.utc(birth.year + years, birth.month, birth.day);
  }

  /// Whole years between a date of birth and now, for display only.
  static int? ageFromDateOfBirth(String dateOfBirth, {DateTime? now}) {
    final birth = parseIhtDate(dateOfBirth);
    if (birth == null) return null;
    final today = now ?? DateTime.now();
    var age = today.year - birth.year;
    final monthDiff = today.month - birth.month;
    if (monthDiff < 0 || (monthDiff == 0 && today.day < birth.day)) age--;
    return age;
  }

  /// Parses `yyyy-MM-dd` as UTC midnight. Anything else is treated as no date.
  static DateTime? parseIhtDate(String value) {
    if (value.isEmpty) return null;
    final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(value);
    if (match == null) return null;
    final year = int.tryParse(match.group(1)!);
    final month = int.tryParse(match.group(2)!);
    final day = int.tryParse(match.group(3)!);
    if (year == null || month == null || day == null) return null;
    if (month < 1 || month > 12 || day < 1 || day > 31) return null;
    return DateTime.utc(year, month, day);
  }

  /// Taper relief. A gift is taxable if made within seven years of death, and
  /// the tax is reduced by the number of whole years survived: 3–4 years 80%,
  /// 4–5 60%, 5–6 40%, 6–7 20%, and nothing once seven years have passed.
  static IhtTaper taperFor(String giftDate, DateTime? deathDate) {
    final gift = parseIhtDate(giftDate);
    if (gift == null || deathDate == null) {
      return const IhtTaper(factor: 1);
    }
    // The page divides by 365.25 days, and the bands depend on getting the same
    // figure, so the divisor is kept identical rather than using calendar years.
    final years =
        deathDate.difference(gift).inMilliseconds / (365.25 * 24 * 3600 * 1000);
    if (years < 0) return IhtTaper(factor: 1, years: years);
    if (years >= 7) return IhtTaper(factor: 0, years: years, exempt: true);
    if (years >= 6) return IhtTaper(factor: 0.2, years: years);
    if (years >= 5) return IhtTaper(factor: 0.4, years: years);
    if (years >= 4) return IhtTaper(factor: 0.6, years: years);
    if (years >= 3) return IhtTaper(factor: 0.8, years: years);
    return IhtTaper(factor: 1, years: years);
  }
}

class _Death {
  final int index;
  final DateTime date;
  const _Death(this.index, this.date);
}

class _Share {
  final int index;
  final double share;
  const _Share(this.index, this.share);
}

class IhtTaper {
  final double factor;
  final double? years;
  final bool exempt;

  const IhtTaper({required this.factor, this.years, this.exempt = false});
}

/// One spouse's half of a gift, with its own seven-year clock.
class IhtGiftHalf {
  final int ownerIndex;
  final String ownerName;
  final double share;
  final double value;
  final double? years;
  final double factor;
  final bool exempt;
  final double countable;

  const IhtGiftHalf({
    required this.ownerIndex,
    required this.ownerName,
    required this.share,
    required this.value,
    required this.years,
    required this.factor,
    required this.exempt,
    required this.countable,
  });
}

class IhtGiftLine {
  final String name;
  final String owner;
  final double value;
  final List<IhtGiftHalf> halves;
  final List<IhtGiftHalf> atThisDeath;

  const IhtGiftLine({
    required this.name,
    required this.owner,
    required this.value,
    required this.halves,
    required this.atThisDeath,
  });
}

class IhtResult {
  final IhtOwner? deceased;
  final IhtOwner? survivor;
  final bool isLast;
  final int deathsCount;
  final bool exemptToSpouse;
  final double assets;
  final double pensionValue;
  final double liabilities;
  final double pensionDrawn;
  final double spouseExemptAmount;
  final double chargeableGifts;
  final List<IhtGiftLine> giftLines;
  final DateTime? deathDate;
  final double grossEstate;
  final double netEstate;
  final double estateForIht;
  final double transferredNrb;
  final double firstDeathChargeable;
  final double nrbTotal;
  final double rnrbTotal;
  final double bands;
  final double taxable;
  final double iht;
  final double? ageAtDeath;
  final bool pensionTaxable;
  final double ihtOnPension;
  final double pensionTaxableIncome;
  final double pensionIncomeTax;
  final double totalTax;

  const IhtResult({
    required this.deceased,
    required this.survivor,
    required this.isLast,
    required this.deathsCount,
    required this.exemptToSpouse,
    required this.assets,
    required this.pensionValue,
    required this.liabilities,
    required this.pensionDrawn,
    required this.spouseExemptAmount,
    required this.chargeableGifts,
    required this.giftLines,
    required this.deathDate,
    required this.grossEstate,
    required this.netEstate,
    required this.estateForIht,
    required this.transferredNrb,
    required this.firstDeathChargeable,
    required this.nrbTotal,
    required this.rnrbTotal,
    required this.bands,
    required this.taxable,
    required this.iht,
    required this.ageAtDeath,
    required this.pensionTaxable,
    required this.ihtOnPension,
    required this.pensionTaxableIncome,
    required this.pensionIncomeTax,
    required this.totalTax,
  });

  bool get hasSecondDeath => deathsCount >= 2;
}
