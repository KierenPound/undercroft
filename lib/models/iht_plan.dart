/// The IHT / income-tax plan for an estate.
///
/// The shape is the one the standalone page's Export/Import JSON used
/// (`site/iht-dashboard.html`, retired 2026-12-16 in favour of the app's own
/// modeller at `iht.undercroftvault.com`). It is left as it was so a document
/// exported from that page still loads without translation, and `normalise()`
/// still accepts a document that predates the current field set.
///
/// The classes are mutable on purpose. This is a form-backed document that the
/// UI edits row by row, not a table of immutable entities, so copying on every
/// keystroke would add noise without buying anything.
library;

/// Owners are capped at two. The survivor and gift-splitting logic is built
/// around a couple, so a third owner would misassign the survivor and the
/// donor's share of a gift.
const int ihtMaxOwners = 2;

/// The frozen bands and rates under the April 2027 regime.
const double ihtDefaultNrb = 325000;
const double ihtDefaultRnrb = 175000;
const double ihtDefaultRate = 40;
const double ihtDefaultPensionIncomeTaxAge = 75;
const double ihtDefaultBeneficiaryRate = 40;

/// Which country's rules a plan is priced under.
///
/// Inheritance tax is reserved to Westminster, so the nil-rate bands, the £2m
/// residence-band taper, the 40% rate and the age-75 pension rule are the same
/// in both. What differs is the income tax a pension drawn by the beneficiaries
/// is charged at, which is why the beneficiary bands are picked per
/// jurisdiction. Scotland's succession rules (Prior Rights and Legal Rights)
/// are deliberately not modelled.
enum IhtJurisdiction {
  englandAndWales,
  scotland;

  /// Stored exactly as the estate's `process_region` is, so the app can map one
  /// to the other without a lookup table.
  String get dbValue => this == IhtJurisdiction.scotland ? 'scotland' : 'ewni';

  String get label =>
      this == IhtJurisdiction.scotland ? 'Scotland' : 'England & Wales';

  static IhtJurisdiction fromDbValue(Object? value) =>
      value == 'scotland'
          ? IhtJurisdiction.scotland
          : IhtJurisdiction.englandAndWales;

  /// The bands a drawn pension can be charged at, as the standalone page lists
  /// them. One band is picked rather than banding the pot progressively,
  /// because the pot sits on top of the beneficiary's other income.
  List<IhtTaxBand> get beneficiaryBands => this == IhtJurisdiction.scotland
      ? const [
          IhtTaxBand(19, 'Starter'),
          IhtTaxBand(20, 'Basic'),
          IhtTaxBand(21, 'Intermediate'),
          IhtTaxBand(42, 'Higher'),
          IhtTaxBand(45, 'Advanced'),
          IhtTaxBand(48, 'Top'),
        ]
      : const [
          IhtTaxBand(20, 'Basic'),
          IhtTaxBand(40, 'Higher'),
          IhtTaxBand(45, 'Additional'),
        ];

  /// The band a plan starts on, and the one it falls back to when the stored
  /// rate is not a band in this jurisdiction.
  double get defaultBeneficiaryRate =>
      this == IhtJurisdiction.scotland ? 42 : 40;
}

/// One income-tax band a drawn pension can be charged at.
class IhtTaxBand {
  final double rate;
  final String label;

  const IhtTaxBand(this.rate, this.label);
}

/// The estate value above which the residence nil-rate band tapers away (£1 of
/// band lost for every £2 over the threshold).
const double ihtRnrbTaperThreshold = 2000000;

int _idCounter = 0;

/// Ids only have to be stable within a document — they key the editable rows.
String newIhtId() =>
    'local-${DateTime.now().microsecondsSinceEpoch}-${_idCounter++}';

/// Reads a number out of whatever the field held: a double from JSON, or the
/// text of a text field, which may carry a currency symbol or thousands commas.
/// Returns null for anything blank, so "no value entered" stays distinct from 0.
double? ihtToAmount(Object? value) {
  if (value == null) return null;
  if (value is num) return value.toDouble();
  final text = value.toString().trim();
  if (text.isEmpty) return null;
  final cleaned = text.replaceAll(RegExp(r'[^0-9.\-]'), '');
  if (cleaned.isEmpty) return null;
  final parsed = double.tryParse(cleaned);
  if (parsed == null || parsed.isNaN) return null;
  return parsed;
}

String _asText(Object? value) => value == null ? '' : value.toString();

/// A residence, a car, a savings pot, a pension or a liability. All five share
/// this shape, exactly as they do on the web page.
class IhtAsset {
  String id;
  String name;
  double? value;

  /// Pensions only: whether this pot is nominated to the beneficiaries, so it
  /// is drawn when the owner dies, rather than passing to a surviving spouse
  /// and only coming out at the second death.
  ///
  /// It sits on the shared row shape rather than on a pension subclass so a pot
  /// is still one kind of row. Every other list ignores it.
  bool toBeneficiaries;

  IhtAsset({
    required this.id,
    this.name = '',
    this.value,
    this.toBeneficiaries = false,
  });

  factory IhtAsset.blank() => IhtAsset(id: newIhtId());

  factory IhtAsset.fromJson(Object? json) {
    final map = json is Map ? json : const {};
    return IhtAsset(
      id: _asText(map['id']),
      name: _asText(map['name']),
      value: ihtToAmount(map['value']),
      toBeneficiaries: map['toBeneficiaries'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'value': value,
        'toBeneficiaries': toBeneficiaries,
      };
}

class IhtOwner {
  String id;
  String name;

  /// ISO `yyyy-MM-dd`, or empty.
  String dateOfBirth;

  /// The age the owner is assumed to have reached at death. The death date is
  /// derived from this and [dateOfBirth], which is what orders the two deaths.
  double? ageAtDeath;

  List<IhtAsset> pensions;

  IhtOwner({
    required this.id,
    this.name = '',
    this.dateOfBirth = '',
    this.ageAtDeath,
    List<IhtAsset>? pensions,
  }) : pensions = pensions ?? [];

  factory IhtOwner.blank() => IhtOwner(id: newIhtId(), pensions: []);

  /// Every pot this owner holds.
  double get pensionTotal =>
      pensions.fold<double>(0, (total, pot) => total + (pot.value ?? 0));

  /// The pots nominated out to beneficiaries, which are drawn at this owner's
  /// death instead of passing to a surviving spouse.
  double get nominatedTotal => pensions
      .where((pot) => pot.toBeneficiaries)
      .fold<double>(0, (total, pot) => total + (pot.value ?? 0));

  factory IhtOwner.fromJson(Object? json) {
    final map = json is Map ? json : const {};
    final pots = map['pensions'];
    return IhtOwner(
      id: _asText(map['id']),
      name: _asText(map['name']),
      dateOfBirth: _asText(map['dateOfBirth']),
      ageAtDeath: ihtToAmount(map['ageAtDeath']),
      pensions: pots is List
          ? pots.map((p) => IhtAsset.fromJson(p)).toList()
          : <IhtAsset>[],
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'dateOfBirth': dateOfBirth,
        'ageAtDeath': ageAtDeath,
        'pensions': pensions.map((p) => p.toJson()).toList(),
      };
}

/// Who a gift came from. A joint gift is each spouse giving half, so each half
/// runs its own seven-year clock to that spouse's death.
const String ihtOwnerOne = 'o1';
const String ihtOwnerTwo = 'o2';
const String ihtOwnerJoint = 'joint';

class IhtGift {
  String id;
  String name;
  double? value;

  /// ISO `yyyy-MM-dd`, or empty.
  String dateOfGift;

  /// [ihtOwnerOne], [ihtOwnerTwo] or [ihtOwnerJoint].
  String owner;

  IhtGift({
    required this.id,
    this.name = '',
    this.value,
    this.dateOfGift = '',
    this.owner = ihtOwnerJoint,
  });

  factory IhtGift.blank() => IhtGift(id: newIhtId());

  factory IhtGift.fromJson(Object? json) {
    final map = json is Map ? json : const {};
    final owner = _asText(map['owner']);
    return IhtGift(
      id: _asText(map['id']),
      name: _asText(map['name']),
      value: ihtToAmount(map['value']),
      dateOfGift: _asText(map['dateOfGift']),
      owner: (owner == ihtOwnerOne || owner == ihtOwnerTwo)
          ? owner
          : ihtOwnerJoint,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'value': value,
        'dateOfGift': dateOfGift,
        'owner': owner,
      };
}

class IhtSettings {
  bool estateToSpouse;
  bool transferBands;
  IhtJurisdiction jurisdiction;
  double nrb;
  double rnrb;
  double ihtRate;
  double pensionIncomeTaxAge;
  double beneficiaryTaxRate;

  IhtSettings({
    this.estateToSpouse = true,
    this.transferBands = true,
    this.jurisdiction = IhtJurisdiction.englandAndWales,
    this.nrb = ihtDefaultNrb,
    this.rnrb = ihtDefaultRnrb,
    this.ihtRate = ihtDefaultRate,
    this.pensionIncomeTaxAge = ihtDefaultPensionIncomeTaxAge,
    this.beneficiaryTaxRate = ihtDefaultBeneficiaryRate,
  });

  factory IhtSettings.fromJson(Object? json) {
    final defaults = IhtSettings();
    if (json is! Map) return defaults;
    final jurisdiction = IhtJurisdiction.fromDbValue(json['jurisdiction']);
    final storedRate = ihtToAmount(json['beneficiaryTaxRate']);
    // A rate that is not a band in this jurisdiction would leave the selector
    // with nothing to show — 42% is not an England & Wales band, 40% is not a
    // Scottish one — so the plan falls back to the jurisdiction's default.
    final rate = storedRate != null &&
            jurisdiction.beneficiaryBands.any((band) => band.rate == storedRate)
        ? storedRate
        : jurisdiction.defaultBeneficiaryRate;
    return IhtSettings(
      estateToSpouse: json['estateToSpouse'] is bool
          ? json['estateToSpouse'] as bool
          : defaults.estateToSpouse,
      transferBands: json['transferBands'] is bool
          ? json['transferBands'] as bool
          : defaults.transferBands,
      jurisdiction: jurisdiction,
      nrb: ihtToAmount(json['nrb']) ?? defaults.nrb,
      rnrb: ihtToAmount(json['rnrb']) ?? defaults.rnrb,
      ihtRate: ihtToAmount(json['ihtRate']) ?? defaults.ihtRate,
      pensionIncomeTaxAge: ihtToAmount(json['pensionIncomeTaxAge']) ??
          defaults.pensionIncomeTaxAge,
      beneficiaryTaxRate: rate,
    );
  }

  Map<String, dynamic> toJson() => {
        'estateToSpouse': estateToSpouse,
        'transferBands': transferBands,
        'jurisdiction': jurisdiction.dbValue,
        'nrb': nrb,
        'rnrb': rnrb,
        'ihtRate': ihtRate,
        'pensionIncomeTaxAge': pensionIncomeTaxAge,
        'beneficiaryTaxRate': beneficiaryTaxRate,
      };
}

class IhtPlan {
  static const int schemaVersion = 1;

  int version;
  String? updatedAt;
  List<IhtOwner> owners;
  List<IhtAsset> residences;
  List<IhtAsset> cars;
  List<IhtAsset> savings;
  List<IhtGift> gifts;
  List<IhtAsset> liabilities;
  IhtSettings settings;

  IhtPlan({
    this.version = schemaVersion,
    this.updatedAt,
    List<IhtOwner>? owners,
    List<IhtAsset>? residences,
    List<IhtAsset>? cars,
    List<IhtAsset>? savings,
    List<IhtGift>? gifts,
    List<IhtAsset>? liabilities,
    IhtSettings? settings,
  })  : owners = owners ?? [],
        residences = residences ?? [],
        cars = cars ?? [],
        savings = savings ?? [],
        gifts = gifts ?? [],
        liabilities = liabilities ?? [],
        settings = settings ?? IhtSettings();

  /// A fresh plan: a couple, and one empty line in each of the three asset
  /// lists, so the first screen is not a wall of nothing.
  factory IhtPlan.fresh() => IhtPlan(
        owners: [IhtOwner.blank(), IhtOwner.blank()],
        residences: [IhtAsset.blank()],
        cars: [IhtAsset.blank()],
        savings: [IhtAsset.blank()],
      );

  factory IhtPlan.fromJson(Object? json) => normalise(json);

  Map<String, dynamic> toJson() => {
        'version': version,
        'updatedAt': updatedAt,
        'owners': owners.map((o) => o.toJson()).toList(),
        'residences': residences.map((a) => a.toJson()).toList(),
        'cars': cars.map((a) => a.toJson()).toList(),
        'savings': savings.map((a) => a.toJson()).toList(),
        'gifts': gifts.map((g) => g.toJson()).toList(),
        'liabilities': liabilities.map((a) => a.toJson()).toList(),
        'settings': settings.toJson(),
      };

  double get residenceTotal => _total(residences);
  double get carTotal => _total(cars);
  double get savingsTotal => _total(savings);
  double get liabilityTotal => _total(liabilities);
  double get assetTotal => residenceTotal + carTotal + savingsTotal;
  double get pensionTotal =>
      owners.fold<double>(0, (total, owner) => total + owner.pensionTotal);

  static double _total(List<IhtAsset> assets) =>
      assets.fold<double>(0, (total, asset) => total + (asset.value ?? 0));

  /// Everything a saved or imported document might be missing, filled in. An
  /// imported file could be an older shape, hand-edited, or simply wrong, so
  /// nothing here trusts its input.
  static IhtPlan normalise(Object? input) {
    final map = input is Map ? input : const {};
    final fresh = IhtPlan.fresh();

    List<IhtAsset> assetList(Object? value, List<IhtAsset> fallback) {
      if (value is! List) return fallback;
      return value.map((e) => IhtAsset.fromJson(e)).toList();
    }

    final owners = <IhtOwner>[];
    final rawOwners = map['owners'];
    if (rawOwners is List) {
      // The model handles a couple only, so an imported or legacy file is
      // capped at two owners.
      for (final raw in rawOwners.take(ihtMaxOwners)) {
        owners.add(IhtOwner.fromJson(raw));
      }
    } else {
      // The page merges a saved document over a fresh default, so a key that is
      // simply absent comes back as a couple rather than an empty form.
      owners.addAll(fresh.owners);
    }

    final gifts = <IhtGift>[];
    final rawGifts = map['gifts'];
    if (rawGifts is List) {
      for (final raw in rawGifts) {
        gifts.add(IhtGift.fromJson(raw));
      }
    }

    // Built once each: assigning fresh ids to one list and then constructing a
    // second list would leave every row with an empty id.
    final residences = assetList(map['residences'], fresh.residences);
    final cars = assetList(map['cars'], fresh.cars);
    final savings = assetList(map['savings'], fresh.savings);
    final liabilities = assetList(map['liabilities'], fresh.liabilities);

    void ensureIds(Iterable<IhtAsset> assets) {
      for (final asset in assets) {
        if (asset.id.isEmpty) asset.id = newIhtId();
      }
    }

    for (final owner in owners) {
      if (owner.id.isEmpty) owner.id = newIhtId();
      ensureIds(owner.pensions);
    }
    for (final gift in gifts) {
      if (gift.id.isEmpty) gift.id = newIhtId();
    }
    ensureIds(residences);
    ensureIds(cars);
    ensureIds(savings);
    ensureIds(liabilities);

    return IhtPlan(
      version: schemaVersion,
      updatedAt: map['updatedAt'] == null ? null : _asText(map['updatedAt']),
      owners: owners,
      residences: residences,
      cars: cars,
      savings: savings,
      gifts: gifts,
      liabilities: liabilities,
      settings: IhtSettings.fromJson(map['settings']),
    );
  }
}

/// Groups a whole number with thousands separators and no currency symbol, so
/// `1200000` becomes `1,200,000`. The editable money fields use this and draw
/// the `£` as a field prefix instead, which keeps the symbol out of the text the
/// caret has to move around.
String ihtGroup(int amount) {
  final digits = amount.abs().toString();
  final buffer = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(',');
    buffer.write(digits[i]);
  }
  return '${amount < 0 ? '-' : ''}$buffer';
}

/// Formats a money amount the way the page does — whole pounds, no decimals.
String ihtGbp(double? amount) => '£${ihtGroup((amount ?? 0).round())}';

/// Renders the stored ISO `yyyy-MM-dd` as the `dd/mm/yyyy` a UK reader expects.
///
/// The document keeps ISO: it is what Supabase, the database and every date
/// comparison want, and it is what the web page writes. Only the screen is
/// British.
String ihtUkDate(String iso) {
  final parts = iso.trim().split('-');
  if (parts.length != 3 || parts[0].length != 4) return iso;
  return '${parts[2]}/${parts[1]}/${parts[0]}';
}

/// Fills in owner names that are still blank, in order, from the estate's
/// identity records.
///
/// Used when a plan is first created: `about_you` already records who the
/// owners are, so the form opens with the right two people in it rather than
/// asking again for names the estate already holds. A name that is already set
/// is left alone, so this can never overwrite a correction.
void ihtSeedOwnerNames(IhtPlan plan, List<String> names) {
  for (var i = 0; i < plan.owners.length && i < names.length; i++) {
    final name = names[i].trim();
    if (plan.owners[i].name.isEmpty && name.isNotEmpty) {
      plan.owners[i].name = name;
    }
  }
}

/// Reads `dd/mm/yyyy` back to the ISO form the document stores, or null if it is
/// not a real date. Accepts `-` and `.` as separators too, because people paste
/// dates from wherever.
String? ihtIsoFromUk(String text) {
  final parts = text.trim().split(RegExp(r'[/\-.]'));
  if (parts.length != 3) return null;
  final day = int.tryParse(parts[0]);
  final month = int.tryParse(parts[1]);
  final year = int.tryParse(parts[2]);
  if (day == null || month == null || year == null) return null;
  if (year < 1000 || day < 1 || day > 31 || month < 1 || month > 12) return null;
  // Round-tripping catches 31 April, and 29 February in a common year.
  final date = DateTime.utc(year, month, day);
  if (date.day != day || date.month != month || date.year != year) return null;
  return '${parts[2].padLeft(4, '0')}-'
      '${month.toString().padLeft(2, '0')}-'
      '${day.toString().padLeft(2, '0')}';
}
