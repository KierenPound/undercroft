import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/iht_plan.dart';
import '../repositories/about_you_repository.dart';
import '../repositories/iht_scenario_repository.dart';
import '../services/estate_service.dart';
import '../services/iht_calculator.dart';
import '../theme/app_palette.dart';

/// The Inheritance Tax & Income Tax Modeller.
///
/// The one implementation, mounted by both entry points: `lib/main.dart` as the
/// app's `/iht-planner` page, where the plan is loaded from Supabase and
/// autosaved back to it, and `lib/main_iht.dart` as the public page at
/// `iht.undercroftvault.com`, where [standalone] is set, there is no account
/// behind it and nothing is kept.
class IhtPlannerView extends ConsumerStatefulWidget {
  /// When true the modeller renders without its own [Scaffold]/[AppBar], so the
  /// desktop desk can mount it inside a pane.
  final bool embedded;

  /// When true there is no account and no estate behind the page, so it must
  /// not claim the figures are being kept. Set by the public web build
  /// (`lib/main_iht.dart`), never by the app.
  final bool standalone;

  const IhtPlannerView({super.key, this.embedded = false, this.standalone = false});

  @override
  ConsumerState<IhtPlannerView> createState() => _IhtPlannerViewState();
}

/// Whether an edit is still owed to the database.
///
/// Named for what the write owes rather than for what a status line would say,
/// because that is what every reader of it needs: [dispose] must know whether
/// anything is still pending, and the view must know whether the last attempt
/// failed, which is the one case the user has to be told about. A write in
/// flight and a write merely scheduled are the same thing to both.
///
/// [owed] is not "saving" because nothing is shown while it is held: the page
/// autosaves, and a chip that appeared on every keystroke would be noise.
enum _SaveState {
  /// The database holds the current figures.
  idle,

  /// An edit has been made and not yet stored.
  owed,

  /// The last attempt to store it failed, so the user is told.
  failed,
}

class _IhtPlannerViewState extends ConsumerState<IhtPlannerView> {
  /// The working document. Once loaded it belongs to this view, not to the
  /// provider, so a background refresh cannot stamp over unsaved typing.
  IhtPlan? _plan;

  /// The estate the plan is saved against; empty until the context resolves.
  String _estateId = '';

  /// Held rather than read from `ref` at write time, because the last write can
  /// be flushed from `dispose()`, where `ref` is no longer usable.
  IhtScenarioRepository? _repository;

  /// Which death the outcome panel is pricing: `'first'`, `'second'`, or null
  /// to follow the order the death dates imply.
  String? _deathView;

  /// Whether anything is still owed to the database, whether the write is
  /// scheduled, in flight, or last failed.
  bool get _writeOwed => _saveState != _SaveState.idle;

  _SaveState _saveState = _SaveState.idle;
  Timer? _debounce;
  bool _writing = false;
  bool _writeAgain = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    // A write is owed by then, so leaving the page mid-edit cannot lose it — and
    // neither can leaving after a failed attempt, which the old "is it saving?"
    // test let through.
    if (_writeOwed) unawaited(_write());
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final repository = ref.read(ihtScenarioRepositoryProvider);
      final estateId = await ref.read(estateIdProvider.future);
      final plan = await ref.read(ihtPlanProvider.future);
      // The estate already knows who its owners are from `about_you`, so a plan
      // with no names in it starts from those records. This runs on every load,
      // not only for a plan that has never been saved: the modeller creates and
      // saves its first plan the moment it is opened, which can be before the
      // owner has been recorded, and such a plan would otherwise stay nameless
      // for good.
      final seeded = await _seedOwnerNames(plan);
      // Jurisdiction is the estate's setting rather than the plan's, so it is
      // read on every load: changing the process region in Settings brings the
      // modeller with it, saved plan or not.
      final regionMoved = await _seedJurisdiction(plan);
      // A plan saved before the owners list showed first names holds full ones;
      // cut them back once, and the write below makes that stick.
      final trimmed = _trimOwnerNames(plan);
      if (!mounted) return;
      setState(() {
        _repository = repository;
        _estateId = estateId;
        _plan = plan;
        // A plan that has never been saved has no row yet, so the write below is
        // owed from the outset rather than waiting for the first edit.
        _saveState = plan.updatedAt == null ? _SaveState.owed : _SaveState.idle;
      });
      // A brand-new plan has no row yet, and a changed one has just moved, so
      // give it one now rather than waiting for the first edit.
      if ((plan.updatedAt == null || seeded || trimmed || regionMoved) &&
          estateId.isNotEmpty) {
        _write();
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _plan = IhtPlan.fresh());
    }
  }

  /// Names the owners from the estate's saved identity records, returning true
  /// if anything was filled in.
  ///
  /// Only a plan with no owner names at all is seeded, so the names are filled
  /// once and a plan that already holds them keeps them: the fields are
  /// editable, so re-seeding could only overwrite a correction. That also makes
  /// this safe to run on every load rather than only on a plan that has never
  /// been saved — which it has to be, because the modeller saves its first plan
  /// on open, potentially before the estate has recorded an owner. A failed
  /// lookup is left silent — the names are editable, so the worst case is
  /// typing what would have been filled in. The record holds a full name; only
  /// its first name goes in.
  Future<bool> _seedOwnerNames(IhtPlan plan) async {
    if (plan.owners.isEmpty ||
        plan.owners.any((owner) => owner.name.trim().isNotEmpty)) {
      return false;
    }
    try {
      final records = await ref.read(aboutYouListProvider.future);
      ihtSeedOwnerNames(
        plan,
        records.map((record) => _firstName(record.fullName)).toList(),
      );
      return plan.owners.any((owner) => owner.name.isNotEmpty);
    } catch (_) {
      return false;
    }
  }

  /// Points the plan at the estate's process region, which Settings owns. True
  /// if the plan moved.
  ///
  /// Jurisdiction is an estate-wide setting rather than a per-plan one, so this
  /// runs on every load and not only for a new plan: changing the process region
  /// in Settings brings the modeller with it. The Assumptions dropdown can still
  /// price the other jurisdiction for a sitting, but a reopened page comes back
  /// to the estate's setting. A failed lookup leaves what the plan already held.
  Future<bool> _seedJurisdiction(IhtPlan plan) async {
    try {
      final region = await ref.read(estateProcessRegionProvider.future);
      final jurisdiction = region == EstateProcessRegion.scotland
          ? IhtJurisdiction.scotland
          : IhtJurisdiction.englandAndWales;
      if (plan.settings.jurisdiction == jurisdiction) return false;
      plan.settings.jurisdiction = jurisdiction;
      plan.settings.beneficiaryTaxRate = jurisdiction.defaultBeneficiaryRate;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Cuts any full names in [plan] back to first names. True if anything moved,
  /// which is the caller's signal that the plan needs writing back.
  bool _trimOwnerNames(IhtPlan plan) {
    var changed = false;
    for (final owner in plan.owners) {
      final first = _firstName(owner.name);
      if (first != owner.name) {
        owner.name = first;
        changed = true;
      }
    }
    return changed;
  }

  /// Every edit lands here. The row that made the change has already written it
  /// into the document; this only schedules the write, so typing does not fire
  /// a request per keystroke.
  void _scheduleSave() {
    _debounce?.cancel();
    // Nothing is shown while this is owed: it is what tells `dispose()` that a
    // write is still pending when the page is left mid-edit. Only a failure is
    // ever put in front of the user.
    _saveState = _SaveState.owed;
    _debounce = Timer(const Duration(milliseconds: 700), _write);
  }

  /// Retries a failed write, from the bar that reports it.
  ///
  /// The state goes back to owed first, so the bar clears while the attempt is
  /// in flight and comes back if it fails again — otherwise tapping would look
  /// like nothing had happened.
  void _retrySave() {
    setState(() => _saveState = _SaveState.owed);
    unawaited(_write());
  }

  Future<void> _write() async {
    final plan = _plan;
    final repository = _repository;
    if (plan == null || repository == null || _estateId.isEmpty) return;
    // Autosave can be asked to write while a write is in flight; rather than
    // queueing up requests, remember that another one is needed and run it when
    // the current one finishes.
    if (_writing) {
      _writeAgain = true;
      return;
    }
    _writing = true;
    try {
      await repository.save(estateId: _estateId, plan: plan);
      if (mounted) setState(() => _saveState = _SaveState.idle);
    } catch (_) {
      if (mounted) setState(() => _saveState = _SaveState.failed);
    } finally {
      _writing = false;
      if (_writeAgain) {
        _writeAgain = false;
        await _write();
      }
    }
  }

  Future<void> _newPlan() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear this model?'),
        content: const Text(
          'This clears every figure on the page. Anything you have already '
          'saved to this estate is replaced by the blank model.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Clear it', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final fresh = IhtPlan.fresh();
    // Clearing is a fresh start, so the owners are re-named from the estate's
    // identity records just as they are on a first visit. Without this the
    // cleared model came back nameless even after the owner was recorded.
    await _seedOwnerNames(fresh);
    await _seedJurisdiction(fresh);
    if (!mounted) return;
    setState(() {
      _plan = fresh;
      _deathView = null;
    });
    await _write();
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plan;
    final body = Container(
      decoration: BoxDecoration(
        gradient: AppPalette.of(context).backgroundGradient,
      ),
      child: plan == null
          ? const Center(child: CircularProgressIndicator())
          : _buildBody(plan),
    );

    if (widget.embedded) return body;

    return Scaffold(
      appBar: AppBar(
        title: const Text('IHT Modeller'),
        backgroundColor: Theme.of(context).colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        // The public build has nothing to clear and nowhere to clear it from:
        // the page starts blank on every visit and keeps nothing, so offering
        // "Clear this model" would only promise an undo that does not exist.
        actions: widget.standalone
            ? null
            : [
                PopupMenuButton<String>(
                  tooltip: 'More',
                  onSelected: (value) {
                    if (value == 'new') unawaited(_newPlan());
                  },
                  itemBuilder: (context) => const [
                    PopupMenuItem(value: 'new', child: Text('Clear this model')),
                  ],
                ),
                const SizedBox(width: 4),
              ],
      ),
      body: body,
    );
  }

  Widget _buildBody(IhtPlan plan) {
    final result = IhtCalculator.compute(plan, deathView: _deathView);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // A failed autosave is the one thing this page has to say out loud: the
        // figures on screen are not being kept, and nothing else would say so.
        // Never in the public build, which has no writes to fail.
        if (!widget.standalone && _saveState == _SaveState.failed) ...[
          _SaveFailureBar(onRetry: _retrySave),
          const SizedBox(height: 16),
        ],
        // The public build's only standing warning, kept outside the fold: the
        // app's version of this page autosaves, so it has nothing to say here.
        if (widget.standalone) ...[
          const _SaveNotice(),
          const SizedBox(height: 16),
        ],
        // How to use it, folded away. An open explanation on top would push the
        // outcome, and the ages under it, past the first screen.
        _IntroCard(standalone: widget.standalone),
        const SizedBox(height: 16),
        // The answer first, then who it is about. Everything that feeds the
        // answer sits below, folded away, so the page opens on the outcome.
        _OutcomeCard(
          plan: plan,
          result: result,
          deathView: _deathView,
          onViewChanged: (view) => setState(() {
            _deathView = view;
          }),
        ),
        const SizedBox(height: 16),
        _PeopleCard(
          plan: plan,
          onChanged: _edited,
          onStructureChanged: () => setState(() {}),
        ),
        const SizedBox(height: 16),
        // The pots live here rather than inside the owners card, so that card
        // stays short enough for the ages to be edited beside the outcome.
        _PensionsCard(
          plan: plan,
          onChanged: _edited,
          onStructureChanged: () => setState(() {}),
        ),
        const SizedBox(height: 16),
        _AssetCard(
          title: 'Residences',
          subtitle: 'Homes in the estate',
          assets: plan.residences,
          emptyText: 'No properties yet.',
          addLabel: 'Add a property',
          onChanged: _edited,
          onStructureChanged: () => setState(() {}),
        ),
        const SizedBox(height: 16),
        _AssetCard(
          title: 'Cars',
          subtitle: 'Vehicles in the estate',
          assets: plan.cars,
          emptyText: 'No vehicles yet.',
          addLabel: 'Add a vehicle',
          onChanged: _edited,
          onStructureChanged: () => setState(() {}),
        ),
        const SizedBox(height: 16),
        _AssetCard(
          title: 'Savings and investments',
          subtitle: 'Everything outside the home and the pensions',
          assets: plan.savings,
          emptyText: 'No savings yet.',
          addLabel: 'Add savings',
          onChanged: _edited,
          onStructureChanged: () => setState(() {}),
        ),
        const SizedBox(height: 16),
        _GiftsCard(
          plan: plan,
          onChanged: _edited,
          onStructureChanged: () => setState(() {}),
        ),
        const SizedBox(height: 16),
        _AssetCard(
          title: 'Liabilities',
          subtitle: 'Mortgages, cards and other debts, deducted from the estate',
          assets: plan.liabilities,
          emptyText: 'No liabilities yet.',
          addLabel: 'Add a liability',
          onChanged: _edited,
          onStructureChanged: () => setState(() {}),
        ),
        const SizedBox(height: 16),
        _SettingsCard(
          plan: plan,
          onChanged: _edited,
          onStructureChanged: () => setState(() {}),
        ),
        const SizedBox(height: 8),
      ],
    );
  }

  /// A field changed but nothing structural did, so no rebuild is needed for
  /// the fields themselves — only for the outcome panel.
  void _edited() {
    setState(() {});
    _scheduleSave();
  }
}

/// Adds an empty row. This changes the layout, so it rebuilds as well as saving.
void _addRow(List<IhtAsset> assets, VoidCallback onStructureChanged) {
  assets.add(IhtAsset.blank());
  onStructureChanged();
}

/// The first name in [name], for a plan or an identity record holding a full
/// one.
///
/// The owners list shows first names only: the full name is already on the
/// estate's identity record, and a phone-width row cannot carry it alongside
/// the two dates.
String _firstName(String name) {
  final trimmed = name.trim();
  final space = trimmed.indexOf(' ');
  return space == -1 ? trimmed : trimmed.substring(0, space);
}

/// Shown when an autosave failed: what is on screen is not in the database, and
/// nothing else on the page would say so.
///
/// A bar rather than a chip in the app bar, because the desk mounts this view
/// without one, and because it has to carry the remedy with it. Outside the
/// folded card for the same reason the public build's notice is — a warning
/// nobody opens is not a warning. Saves that work stay silent.
class _SaveFailureBar extends StatelessWidget {
  final VoidCallback onRetry;

  const _SaveFailureBar({required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(14);
    return Material(
      color: scheme.errorContainer,
      borderRadius: radius,
      child: InkWell(
        borderRadius: radius,
        onTap: onRetry,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.cloud_off, size: 20, color: scheme.onErrorContainer),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'This change has not been saved. Tap to try again.',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                    color: scheme.onErrorContainer,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The public web build's standing warning: this page has no account behind it,
/// so nothing typed here survives the tab being closed.
///
/// Deliberately outside the folded "How to use this" card. That card is shut on
/// load, and a warning nobody opens is not a warning. The app's version of the
/// same page autosaves to the estate, so it never shows this.
///
/// It carries the link to the app because it is the page's one call to action:
/// the figures entered here cannot be given to the visitor afterwards, so the
/// only way to keep them is to go and get the app.
class _SaveNotice extends StatelessWidget {
  const _SaveNotice();

  /// The site's front page, which has the App Store and Google Play buttons in
  /// its first screen — so the visitor is one tap from a store, not two.
  static final Uri _appPage = Uri.parse('https://undercroftvault.com/');

  /// Opens the site in a new tab.
  ///
  /// A new tab rather than handing this page over: nothing here is stored, so
  /// navigating away would throw away every figure on it.
  static Future<void> _openAppPage() async {
    try {
      await launchUrl(_appPage, mode: LaunchMode.externalApplication);
    } catch (_) {
      // A link that will not open is not worth interrupting the page over.
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final radius = BorderRadius.circular(14);
    return Material(
      color: palette.accent.withValues(alpha: 0.10),
      borderRadius: radius,
      // The whole notice is the link, not just the words: the sentence is a
      // single instruction, and a four-word tap target is a small one on a
      // phone. The underline and the trailing icon are what say so.
      child: InkWell(
        borderRadius: radius,
        onTap: _openAppPage,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.phone_iphone, size: 20, color: palette.accent),
              const SizedBox(width: 10),
              Expanded(
                child: Text.rich(
                  const TextSpan(
                    children: [
                      TextSpan(text: 'Nothing here is saved — '),
                      TextSpan(
                        text: 'install the UnderCroft app',
                        style: TextStyle(decoration: TextDecoration.underline),
                      ),
                      TextSpan(text: ' to keep your figures.'),
                    ],
                  ),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                    color: palette.accent,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.open_in_new, size: 16, color: palette.accent),
            ],
          ),
        ),
      ),
    );
  }
}

/// How to use the page, and the caveats that go with it. Sits at the very top.
///
/// Folded away by default, because the outcome and the owners sit directly
/// beneath it: an open explanation between them and the top of the screen would
/// push the ages past the fold, which is the one thing this page is arranged to
/// avoid. The subtitle still carries the standing caveat, so it reads even shut.
class _IntroCard extends StatelessWidget {
  /// True in the public web build, where there is no estate to save into.
  final bool standalone;

  const _IntroCard({required this.standalone});

  static const List<(String, String)> _steps = [
    (
      'Name the owners',
      'with their dates of birth and the age each is expected to die. The '
          'outcome follows as you type, and the age at death is the figure to '
          'try out — change it and watch the tax move.'
    ),
    (
      'Add what the estate holds',
      '— homes, cars and savings, and each person\'s pension pots. Every pot '
          'under Pensions carries a switch: left on, the pot is paid to the '
          'beneficiaries at its owner\'s death; switched off, it passes to the '
          'spouse and comes out at the second death.'
    ),
    (
      'Add gifts and debts',
      '— anything given away in the seven years before a death, and mortgages '
          'or other liabilities, which come straight off the estate.'
    ),
    (
      'Look at each death in turn',
      'with the First death and Second death buttons on the outcome above.'
    ),
    (
      'Check the assumptions',
      'at the foot of the page: the bands, the rates, and whether everything '
          'passes to a surviving spouse. The defaults are the April 2027 '
          'figures.'
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = AppPalette.of(context);
    return _SectionCard(
      title: 'How to use this',
      subtitle: 'Estimates only, not advice — tap for the steps',
      children: [
        for (final (lead, body) in _steps)
          Padding(
            padding: const EdgeInsets.only(bottom: 9),
            child: Text.rich(
              TextSpan(
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.45,
                  color: scheme.onSurface.withValues(alpha: 0.85),
                ),
                children: [
                  TextSpan(
                    text: '$lead ',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                  TextSpan(text: body),
                ],
              ),
            ),
          ),
        // The app's version of this page autosaves to the estate, so it says so
        // here. The public build has already carried that warning at the top of
        // the page, above the fold, so it adds nothing further.
        if (!standalone)
          Text(
            'Everything is saved to this estate as you type — there is '
            'nothing to press.',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: palette.accent,
            ),
          ),
        const SizedBox(height: 16),
        Divider(height: 1, color: scheme.outlineVariant),
        const SizedBox(height: 14),
        Row(
          children: [
            Icon(
              Icons.calculate_outlined,
              size: 20,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Text(
              'Estimates only — not advice',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'This models inheritance tax for a death on or after 6 April 2027, '
          'when unused pension pots start counting towards the estate. The '
          'figures are a working estimate to help you plan, not a tax return '
          'and not professional advice. Where a pension has already borne '
          'inheritance tax, the income-tax relief on it is apportioned by the '
          'pension\'s share of the estate — a method that is still provisional, '
          'so treat that line as an estimate. Speak to a solicitor or an '
          'adviser before relying on any of it.',
          style: TextStyle(
            fontSize: 13.5,
            height: 1.45,
            color: scheme.onSurface.withValues(alpha: 0.8),
          ),
        ),
      ],
    );
  }
}

/// A titled card that holds a list of editable rows.
class _SectionCard extends StatefulWidget {
  final String title;
  final String? subtitle;
  final String? summary;
  final Widget? trailing;

  /// Whether the header folds the body away. The Outcome and Owners cards say
  /// no, because they are the two things worth seeing without a tap; the input
  /// sections say yes, so the page opens on the answer rather than the form.
  final bool collapsible;

  final List<Widget> children;

  const _SectionCard({
    required this.title,
    this.subtitle,
    this.summary,
    this.trailing,
    this.collapsible = true,
    required this.children,
  });

  @override
  State<_SectionCard> createState() => _SectionCardState();
}

class _SectionCardState extends State<_SectionCard> {
  /// A card that cannot collapse is always open.
  late bool _expanded = !widget.collapsible;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final header = Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // The title shrinks to fit rather than wrapping. A trailing set
              // of chips can leave little room, and a word like "Outcome" has
              // no space to break at, so it would split mid-word.
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  widget.title,
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              if (widget.subtitle != null) ...[
                const SizedBox(height: 2),
                Text(
                  widget.subtitle!,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (widget.trailing != null) widget.trailing!,
        if (widget.collapsible) ...[
          const SizedBox(width: 4),
          Icon(
            _expanded ? Icons.expand_less : Icons.expand_more,
            color: scheme.onSurfaceVariant,
          ),
        ],
      ],
    );

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      decoration: BoxDecoration(
        color: AppPalette.of(context).cardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.collapsible)
            InkWell(
              onTap: () => setState(() => _expanded = !_expanded),
              borderRadius: BorderRadius.circular(10),
              child: header,
            )
          else
            header,
          if (widget.summary != null) ...[
            const SizedBox(height: 10),
            Text(
              widget.summary!,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppPalette.of(context).accent,
              ),
            ),
          ],
          if (_expanded) ...[
            const SizedBox(height: 12),
            ...widget.children,
          ],
        ],
      ),
    );
  }
}

/// A text field seeded once from the document.
///
/// The document is the source of truth, but the field keeps its own controller:
/// re-seeding on every rebuild would fight the cursor. Rows are keyed by their
/// id, so a row that is replaced gets a fresh controller and the right text.
class _PlanField extends StatefulWidget {
  final String? label;
  final String hint;
  final Object? value;

  /// Called with the raw text. The caller decides how to read it.
  final ValueChanged<String> onChanged;
  final bool numeric;
  final bool styleAsMoney;
  final bool showDatePicker;

  /// Tightens the field so three of them can share one phone row: less padding,
  /// a smaller value, and a narrower date-picker button. Used by the owners row,
  /// where the name, date of birth and age sit side by side.
  final bool compact;

  /// One notch down again from [compact], for the value only. Used by the date
  /// of birth, whose `dd/mm/yyyy` and calendar button are the longest things
  /// sharing the owners row. The label stays the same size as its neighbours',
  /// so the three fields keep squaring up with each other.
  final bool small;

  const _PlanField({
    this.label,
    required this.hint,
    required this.value,
    required this.onChanged,
    this.numeric = false,
    this.styleAsMoney = false,
    this.showDatePicker = false,
    this.compact = false,
    this.small = false,
  });

  @override
  State<_PlanField> createState() => _PlanFieldState();
}

class _PlanFieldState extends State<_PlanField> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    // Seed once from the document. A date is stored ISO and shown British, and a
    // money field is grouped; every other field just shows what it holds.
    final value = widget.value;
    final String text;
    if (widget.showDatePicker) {
      text = value == null ? '' : ihtUkDate(value.toString());
    } else if (widget.styleAsMoney) {
      final amount = ihtToAmount(value);
      text = amount == null ? '' : ihtGroup(amount.round());
    } else if (value == null) {
      text = '';
    } else if (value is double && value == value.roundToDouble()) {
      text = value.toInt().toString();
    } else {
      text = value.toString();
    }
    _controller = TextEditingController(text: text);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Rewrites the money text with thousands separators as it is typed.
  ///
  /// The caret is kept the same number of digits from the right, so typing and
  /// backspacing at the end behave, and an edit in the middle lands where the
  /// reader expects.
  void _regroupMoney() {
    final text = _controller.text;
    final amount = ihtToAmount(text);
    if (amount == null) return;
    final grouped = ihtGroup(amount.round());
    if (grouped == text) return;
    final selection = _controller.selection;
    final offset = selection.isValid
        ? selection.baseOffset.clamp(0, text.length)
        : text.length;
    final digitsToTheRight =
        text.substring(offset).replaceAll(RegExp(r'[^0-9]'), '').length;
    var caret = grouped.length;
    var seen = 0;
    while (caret > 0 && seen < digitsToTheRight) {
      caret--;
      if (RegExp(r'[0-9]').hasMatch(grouped[caret])) seen++;
    }
    _controller.value = TextEditingValue(
      text: grouped,
      selection: TextSelection.collapsed(offset: caret),
    );
  }

  /// The caller works in the stored forms — ISO dates and plain numbers — so a
  /// date is converted back out of the British text before it is handed on, and
  /// a money field is grouped before it is.
  void _handleChanged(String raw) {
    if (widget.styleAsMoney) {
      _regroupMoney();
      widget.onChanged(_controller.text);
      return;
    }
    if (widget.showDatePicker) {
      final iso = ihtIsoFromUk(raw);
      // Half-typed dates are left alone, so the document keeps the last real one.
      if (iso != null) widget.onChanged(iso);
      return;
    }
    widget.onChanged(raw);
  }

  Future<void> _pickDate() async {
    final iso = ihtIsoFromUk(_controller.text);
    final initial =
        (iso == null ? null : IhtCalculator.parseIhtDate(iso)) ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(1900),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    final pickedIso = '${picked.year.toString().padLeft(4, '0')}-'
        '${picked.month.toString().padLeft(2, '0')}-'
        '${picked.day.toString().padLeft(2, '0')}';
    _controller.text = ihtUkDate(pickedIso);
    widget.onChanged(pickedIso);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.label != null) ...[
          Text(
            widget.label!,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.2,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
        ],
        TextField(
          controller: _controller,
          onChanged: _handleChanged,
          keyboardType: widget.numeric
              ? const TextInputType.numberWithOptions(decimal: true)
              : TextInputType.text,
          style: TextStyle(
            fontSize: widget.small ? 13 : (widget.compact ? 14 : 15),
            fontWeight: FontWeight.w600,
            color: widget.styleAsMoney ? AppPalette.of(context).accent : scheme.onSurface,
          ),
          decoration: InputDecoration(
            hintText: widget.hint,
            prefixText: widget.styleAsMoney ? '£' : null,
            isDense: true,
            border: const OutlineInputBorder(),
            contentPadding: EdgeInsets.symmetric(
              horizontal: widget.small ? 6 : (widget.compact ? 8 : 10),
              vertical: widget.compact ? 10 : 12,
            ),
            // Deliberately not an [IconButton], for the reason spelled out on
            // [_OwnerIcon]: Material forces an icon button's tap target out to
            // 48 px whatever size it is handed, which on a phone took the width
            // the date's own text needed and clipped its last digit. A plain
            // icon in a tappable box is the size it looks.
            suffixIcon: widget.showDatePicker
                ? Tooltip(
                    message: 'Pick a date',
                    child: InkResponse(
                      onTap: _pickDate,
                      radius: 18,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 5),
                        child: Icon(
                          Icons.calendar_today_outlined,
                          size: widget.small ? 15 : 17,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  )
                : null,
            suffixIconConstraints: widget.compact
                ? BoxConstraints(minWidth: widget.small ? 24 : 30, minHeight: 34)
                : null,
          ),
        ),
      ],
    );
  }
}

class _PeopleCard extends StatelessWidget {
  final IhtPlan plan;
  final VoidCallback onChanged;
  final VoidCallback onStructureChanged;

  const _PeopleCard({
    required this.plan,
    required this.onChanged,
    required this.onStructureChanged,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return _SectionCard(
      title: 'Owners',
      subtitle: 'Who the estate belongs to, and roughly when each dies',
      // Kept open below the Outcome, so the names and death ages are in view
      // alongside the figures they produced.
      collapsible: false,
      children: [
        // Both owners sit in one box. They share the same three columns, so the
        // column names are written once at the top of it rather than repeated
        // in a box of its own per owner.
        if (plan.owners.isNotEmpty)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: scheme.surface.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _OwnerHeaderRow(),
                const SizedBox(height: 6),
                for (var i = 0; i < plan.owners.length; i++) ...[
                  if (i > 0)
                    Divider(height: 20, color: scheme.outlineVariant),
                  _OwnerBlock(
                    key: ValueKey(plan.owners[i].id),
                    owner: plan.owners[i],
                    onRemove: () {
                      plan.owners.removeAt(i);
                      onStructureChanged();
                    },
                    onChanged: onChanged,
                  ),
                ],
              ],
            ),
          ),
        if (plan.owners.isEmpty)
          Text(
            'No owners yet.',
            style: TextStyle(
              fontSize: 13.5,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        // The model is built around a couple, so a third owner would misassign
        // the survivor and the donor's share of a gift. Hide the control at two.
        if (plan.owners.length < ihtMaxOwners) ...[
          const SizedBox(height: 12),
          _AddButton(
            label: 'Add the second owner',
            onPressed: () {
              plan.owners.add(IhtOwner.blank());
              onStructureChanged();
            },
          ),
        ],
      ],
    );
  }
}

/// The square one owner row's icon buttons occupy, at either end. Sized to the
/// height of a field, so a button sits level with the boxes beside it.
const double _ownerIconSize = 20;

/// The three owner columns, laid out in one place so the header row and every
/// owner row cannot drift apart: same flexes, same gaps, and the same reserved
/// square at either end.
///
/// [leading] and [trailing] are what fill those squares — the info and remove
/// buttons on an owner's row, and nothing on the header row.
Widget _ownerColumns({
  required Widget name,
  required Widget dateOfBirth,
  required Widget age,
  Widget? leading,
  Widget? trailing,
}) {
  return Row(
    children: [
      SizedBox(width: _ownerIconSize, child: leading),
      const SizedBox(width: 4),
      Expanded(flex: 5, child: name),
      const SizedBox(width: 6),
      // The date is the widest value of the three — `dd/mm/yyyy` measures about
      // 75 px on a phone, and the calendar to its right reserves another 25 — so
      // it takes the largest share. It is no longer given half the row as it
      // once was: at six parts of thirteen it was a few pixels short and clipped
      // its last digit. The gaps either side of it are narrowed to 6 px so that
      // the part handed to the age below costs it a little less than it would
      // otherwise. The name takes the next largest, as its value is the one that
      // varies.
      Expanded(flex: 7, child: dateOfBirth),
      const SizedBox(width: 6),
      // The age gets what is left, which was the one column short of room: two
      // parts fitted "52" and nothing wider, and left the heading scaled down.
      Expanded(flex: 3, child: age),
      SizedBox(width: _ownerIconSize, child: trailing),
    ],
  );
}

/// The three column names, written once above both owners.
class _OwnerHeaderRow extends StatelessWidget {
  const _OwnerHeaderRow();

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: 11.5,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.2,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    // The names shrink rather than wrap: a two-line column name pushes every
    // owner row down for nothing.
    Widget label(String text) => FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(text, style: style, maxLines: 1, softWrap: false),
        );
    return _ownerColumns(
      name: label('Name'),
      dateOfBirth: label('Date of birth'),
      age: label('Dies at'),
    );
  }
}

/// A small icon button for an owner row, sitting at one end of it, level with
/// the fields beside it.
///
/// Deliberately not an [IconButton]: Material pads an icon button's tap target
/// out to 48 px whatever size it is handed, which made the buttons over twice
/// the height of the fields they sit beside.
class _OwnerIcon extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;

  const _OwnerIcon({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkResponse(
        onTap: onPressed,
        radius: 16,
        child: SizedBox(
          width: _ownerIconSize,
          height: _ownerIconSize,
          child: Icon(
            icon,
            size: 16,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// One owner's line in the owners box: the three fields, with the dates button
/// and the remove button stacked at its right-hand edge.
///
/// The dates behind the fields — the age reached now, and the date that age at
/// death works out to — are detail rather than the figure being read, so they
/// open in a box of their own rather than taking a line on every owner.
class _OwnerBlock extends StatelessWidget {
  final IhtOwner owner;
  final VoidCallback onRemove;
  final VoidCallback onChanged;

  const _OwnerBlock({
    super.key,
    required this.owner,
    required this.onRemove,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final deathDate = IhtCalculator.deathDateFor(owner);
    final ageNow = IhtCalculator.ageFromDateOfBirth(owner.dateOfBirth);

    final parts = <String>[
      if (ageNow != null) 'Aged $ageNow now',
      if (deathDate != null)
        'Death ${deathDate.day.toString().padLeft(2, '0')}/'
            '${deathDate.month.toString().padLeft(2, '0')}/'
            '${deathDate.year}',
    ];

    // No labels: the column names are in the box's header row above. The two
    // buttons go one at each end of the row, level with the fields, so neither
    // takes width from the name.
    return _ownerColumns(
      leading: _OwnerIcon(
        tooltip: 'When this owner is expected to die',
        icon: Icons.info_outline,
        onPressed: () => _showDates(context, parts),
      ),
      name: _PlanField(
        hint: 'First name',
        value: owner.name,
        compact: true,
        onChanged: (text) => owner.name = text,
      ),
      dateOfBirth: _PlanField(
        hint: 'dd/mm/yyyy',
        value: owner.dateOfBirth,
        compact: true,
        small: true,
        showDatePicker: true,
        onChanged: (iso) {
          owner.dateOfBirth = iso;
          onChanged();
        },
      ),
      age: _PlanField(
        hint: 'Age',
        value: owner.ageAtDeath,
        compact: true,
        small: true,
        numeric: true,
        onChanged: (text) {
          owner.ageAtDeath = ihtToAmount(text);
          onChanged();
        },
      ),
      trailing: _OwnerIcon(
        tooltip: 'Remove this owner',
        icon: Icons.remove_circle_outline,
        onPressed: onRemove,
      ),
    );
  }

  /// The two dates read off the fields, shown on their own rather than in the
  /// row, so an owner who never opens it costs the list nothing.
  void _showDates(BuildContext context, List<String> parts) {
    final name = owner.name.trim();
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(name.isEmpty ? 'This owner' : name),
        content: Text(
          parts.isEmpty
              ? 'Enter a date of birth and an age at death to work out when this '
                  'death falls.'
              : parts.join(' · '),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }
}

/// The pension pots, grouped by owner and kept out of the owners card.
///
/// Each pot carries its own election — paid to the beneficiaries at its owner's
/// death, or passed to a spouse and drawn at the second death — so one owner's
/// pots can be split, and the owners card above stays short.
class _PensionsCard extends StatelessWidget {
  final IhtPlan plan;
  final VoidCallback onChanged;
  final VoidCallback onStructureChanged;

  const _PensionsCard({
    required this.plan,
    required this.onChanged,
    required this.onStructureChanged,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final count = plan.owners.fold<int>(0, (sum, o) => sum + o.pensions.length);
    final total = plan.owners.fold<double>(0, (sum, o) => sum + o.pensionTotal);

    return _SectionCard(
      title: 'Pensions',
      subtitle: 'Each pot is paid out at its owner\'s death, or passes to a spouse',
      summary: '$count pot${count == 1 ? '' : 's'} · ${ihtGbp(total)}',
      children: [
        if (plan.owners.isEmpty)
          Text(
            'Add an owner first — every pension pot belongs to one of them.',
            style: TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant),
          ),
        for (var i = 0; i < plan.owners.length; i++) ...[
          if (i > 0) const SizedBox(height: 18),
          _OwnerPensions(
            key: ValueKey(plan.owners[i].id),
            owner: plan.owners[i],
            index: i,
            onChanged: onChanged,
            onStructureChanged: onStructureChanged,
          ),
        ],
      ],
    );
  }
}

/// One owner's pots, under a heading carrying their name.
class _OwnerPensions extends StatelessWidget {
  final IhtOwner owner;
  final int index;
  final VoidCallback onChanged;
  final VoidCallback onStructureChanged;

  const _OwnerPensions({
    super.key,
    required this.owner,
    required this.index,
    required this.onChanged,
    required this.onStructureChanged,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = owner.name.trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                name.isEmpty ? 'Owner ${index + 1}' : name,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
            ),
            Text(
              '${owner.pensions.length} pot${owner.pensions.length == 1 ? '' : 's'}'
              ' · ${ihtGbp(owner.pensionTotal)}',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ],
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < owner.pensions.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          _AssetRow(
            key: ValueKey(owner.pensions[i].id),
            asset: owner.pensions[i],
            nameHint: 'e.g. workplace SIPP',
            showBeneficiaryToggle: true,
            onChanged: onChanged,
            onRemove: () {
              owner.pensions.removeAt(i);
              onStructureChanged();
            },
          ),
        ],
        if (owner.pensions.isEmpty)
          Text(
            'No pension pots yet.',
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
        const SizedBox(height: 8),
        _AddButton(
          label: 'Add a pension pot',
          onPressed: () => _addRow(owner.pensions, onStructureChanged),
        ),
      ],
    );
  }
}

class _AssetCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final List<IhtAsset> assets;
  final String emptyText;
  final String addLabel;
  final VoidCallback onChanged;
  final VoidCallback onStructureChanged;

  const _AssetCard({
    required this.title,
    required this.subtitle,
    required this.assets,
    required this.emptyText,
    required this.addLabel,
    required this.onChanged,
    required this.onStructureChanged,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final total = assets.fold<double>(0, (sum, a) => sum + (a.value ?? 0));
    return _SectionCard(
      title: title,
      subtitle: subtitle,
      summary: '${assets.length} item${assets.length == 1 ? '' : 's'} · ${ihtGbp(total)}',
      children: [
        for (var i = 0; i < assets.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          _AssetRow(
            key: ValueKey(assets[i].id),
            asset: assets[i],
            onChanged: onChanged,
            onRemove: () {
              assets.removeAt(i);
              onStructureChanged();
            },
          ),
        ],
        if (assets.isEmpty)
          Text(
            emptyText,
            style: TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant),
          ),
        const SizedBox(height: 12),
        _AddButton(
          label: addLabel,
          onPressed: () => _addRow(assets, onStructureChanged),
        ),
      ],
    );
  }
}

class _AssetRow extends StatelessWidget {
  final IhtAsset asset;
  final String nameHint;
  final VoidCallback onChanged;
  final VoidCallback onRemove;

  /// Pensions only: shows the "to the beneficiaries" switch, which decides
  /// whether this pot comes out at its owner's death or passes over to a
  /// surviving spouse. Plain assets leave it off.
  final bool showBeneficiaryToggle;

  const _AssetRow({
    super.key,
    required this.asset,
    this.nameHint = 'What is it?',
    this.showBeneficiaryToggle = false,
    required this.onChanged,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          flex: 3,
          child: _PlanField(
            hint: nameHint,
            value: asset.name,
            onChanged: (text) => asset.name = text,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 2,
          child: _PlanField(
            hint: 'value',
            value: asset.value,
            numeric: true,
            styleAsMoney: true,
            onChanged: (text) {
              asset.value = ihtToAmount(text);
              onChanged();
            },
          ),
        ),
        IconButton(
          tooltip: 'Remove',
          icon: const Icon(Icons.remove_circle_outline, size: 20),
          onPressed: onRemove,
        ),
      ],
    );
    if (!showBeneficiaryToggle) return row;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        row,
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 2),
          child: Row(
            children: [
              Icon(
                Icons.volunteer_activism_outlined,
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  asset.toBeneficiaries
                      ? 'Paid to the beneficiaries at this death'
                      : 'Passes to the spouse, drawn at the second death',
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                ),
              ),
              Switch(
                value: asset.toBeneficiaries,
                onChanged: (v) {
                  asset.toBeneficiaries = v;
                  onChanged();
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _GiftsCard extends StatelessWidget {
  final IhtPlan plan;
  final VoidCallback onChanged;
  final VoidCallback onStructureChanged;

  const _GiftsCard({
    required this.plan,
    required this.onChanged,
    required this.onStructureChanged,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final result = IhtCalculator.compute(plan);
    final total = plan.gifts.fold<double>(0, (sum, g) => sum + (g.value ?? 0));

    return _SectionCard(
      title: 'Gifts',
      subtitle: 'Anything given away in the seven years before a death',
      summary: '${plan.gifts.length} gift${plan.gifts.length == 1 ? '' : 's'} · ${ihtGbp(total)}',
      children: [
        for (var i = 0; i < plan.gifts.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          _GiftRow(
            key: ValueKey(plan.gifts[i].id),
            gift: plan.gifts[i],
            plan: plan,
            onChanged: onChanged,
            onRemove: () {
              plan.gifts.removeAt(i);
              onStructureChanged();
            },
          ),
        ],
        if (plan.gifts.isEmpty)
          Text(
            'No gifts yet.',
            style: TextStyle(fontSize: 13.5, color: scheme.onSurfaceVariant),
          ),
        const SizedBox(height: 12),
        _AddButton(
          label: 'Add a gift',
          onPressed: () {
            plan.gifts.add(IhtGift.blank());
            onStructureChanged();
          },
        ),
        if (result.chargeableGifts > 0) ...[
          const SizedBox(height: 12),
          Text(
            '${ihtGbp(result.chargeableGifts)} of those gifts still bites at this death, '
            'after taper relief.',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: AppPalette.of(context).accent,
            ),
          ),
        ],
      ],
    );
  }
}

class _GiftRow extends StatelessWidget {
  final IhtGift gift;
  final IhtPlan plan;
  final VoidCallback onChanged;
  final VoidCallback onRemove;

  const _GiftRow({
    super.key,
    required this.gift,
    required this.plan,
    required this.onChanged,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    String ownerLabel(int index, String fallback) {
      if (index >= plan.owners.length) return fallback;
      final name = plan.owners[index].name.trim();
      return name.isEmpty ? fallback : name;
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                flex: 3,
                child: _PlanField(
                  hint: 'What was given?',
                  value: gift.name,
                  onChanged: (text) => gift.name = text,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: _PlanField(
                  hint: 'value',
                  value: gift.value,
                  numeric: true,
                  styleAsMoney: true,
                  onChanged: (text) {
                    gift.value = ihtToAmount(text);
                    onChanged();
                  },
                ),
              ),
              IconButton(
                tooltip: 'Remove',
                icon: const Icon(Icons.remove_circle_outline, size: 20),
                onPressed: onRemove,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: _PlanField(
                  label: 'Date of gift',
                  hint: 'dd/mm/yyyy',
                  value: gift.dateOfGift,
                  showDatePicker: true,
                  onChanged: (iso) {
                    gift.dateOfGift = iso;
                    onChanged();
                  },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Made by',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.2,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 4),
                    DropdownButtonFormField<String>(
                      initialValue: gift.owner,
                      isDense: true,
                      decoration: const InputDecoration(
                        isDense: true,
                        border: OutlineInputBorder(),
                        contentPadding:
                            EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                      ),
                      items: [
                        DropdownMenuItem(
                          value: ihtOwnerOne,
                          child: Text(ownerLabel(0, 'Owner 1')),
                        ),
                        if (plan.owners.length > 1)
                          DropdownMenuItem(
                            value: ihtOwnerTwo,
                            child: Text(ownerLabel(1, 'Owner 2')),
                          ),
                        const DropdownMenuItem(
                          value: ihtOwnerJoint,
                          child: Text('Joint'),
                        ),
                      ],
                      onChanged: (value) {
                        gift.owner = value ?? ihtOwnerJoint;
                        onChanged();
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  final IhtPlan plan;
  final VoidCallback onChanged;
  final VoidCallback onStructureChanged;

  const _SettingsCard({
    required this.plan,
    required this.onChanged,
    required this.onStructureChanged,
  });

  @override
  Widget build(BuildContext context) {
    final settings = plan.settings;
    final scheme = Theme.of(context).colorScheme;

    Widget toggle({
      required String title,
      required String note,
      required bool value,
      required ValueChanged<bool> onChangedValue,
      bool enabled = true,
    }) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    note,
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Switch(
              value: value,
              onChanged: enabled
                  ? (v) {
                      onChangedValue(v);
                      onChanged();
                    }
                  : null,
            ),
          ],
        ),
      );
    }

    Widget dropdownField<T>({
      required String label,
      required T value,
      required List<DropdownMenuItem<T>> items,
      required ValueChanged<T> onChangedValue,
    }) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.2,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          DropdownButtonFormField<T>(
            initialValue: value,
            isDense: true,
            decoration: const InputDecoration(
              isDense: true,
              border: OutlineInputBorder(),
              contentPadding:
                  EdgeInsets.symmetric(horizontal: 10, vertical: 12),
            ),
            items: items,
            onChanged: (v) {
              if (v != null) onChangedValue(v);
            },
          ),
        ],
      );
    }

    return _SectionCard(
      title: 'Assumptions',
      subtitle: 'The bands and rates the estimate uses',
      children: [
        dropdownField<IhtJurisdiction>(
          label: 'Jurisdiction',
          value: settings.jurisdiction,
          items: IhtJurisdiction.values
              .map((j) => DropdownMenuItem(value: j, child: Text(j.label)))
              .toList(),
          onChangedValue: (value) {
            if (value == settings.jurisdiction) return;
            settings.jurisdiction = value;
            // The old rate is rarely a band in the new jurisdiction — 42% is
            // not an England & Wales band, 40% is not a Scottish one — so it
            // resets to the new jurisdiction's default.
            settings.beneficiaryTaxRate = value.defaultBeneficiaryRate;
            onChanged();
          },
        ),
        if (settings.jurisdiction == IhtJurisdiction.scotland)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Scotland shares the UK inheritance-tax bands, rate and age-75 '
              'pension rule. Its succession rules — Prior Rights and Legal '
              'Rights — are not modelled.',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ),
        const SizedBox(height: 10),
        toggle(
          title: 'Everything passes to the surviving spouse',
          note: 'No inheritance tax on the first death, and both bands transfer.',
          value: settings.estateToSpouse,
          onChangedValue: (v) => settings.estateToSpouse = v,
          // Meaningless with a single owner: there is no spouse to exempt to.
          enabled: plan.owners.length > 1,
        ),
        toggle(
          title: 'Transfer any unused band between spouses',
          note: 'The survivor\'s bands are topped up by whatever the first death '
              'did not use. Needs the box above.',
          value: settings.transferBands,
          onChangedValue: (v) => settings.transferBands = v,
          enabled: plan.owners.length > 1 && settings.estateToSpouse,
        ),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _PlanField(
                label: 'Nil-rate band',
                hint: '325000',
                value: settings.nrb,
                numeric: true,
                onChanged: (text) {
                  settings.nrb = ihtToAmount(text) ?? 0;
                  onChanged();
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _PlanField(
                label: 'Residence band',
                hint: '175000',
                value: settings.rnrb,
                numeric: true,
                onChanged: (text) {
                  settings.rnrb = ihtToAmount(text) ?? 0;
                  onChanged();
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _PlanField(
                label: 'IHT rate %',
                hint: '40',
                value: settings.ihtRate,
                numeric: true,
                onChanged: (text) {
                  settings.ihtRate = ihtToAmount(text) ?? 0;
                  onChanged();
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _PlanField(
                label: 'Pension income tax age',
                hint: '75',
                value: settings.pensionIncomeTaxAge,
                numeric: true,
                onChanged: (text) {
                  settings.pensionIncomeTaxAge = ihtToAmount(text) ?? 0;
                  onChanged();
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        dropdownField<double>(
          label: 'Beneficiary rate — income tax on a drawn pension',
          value: settings.beneficiaryTaxRate,
          items: settings.jurisdiction.beneficiaryBands
              .map((band) => DropdownMenuItem(
                    value: band.rate,
                    child: Text('${band.rate.round()}% — ${band.label}'),
                  ))
              .toList(),
          onChangedValue: (value) {
            settings.beneficiaryTaxRate = value;
            onChanged();
          },
        ),
      ],
    );
  }
}

class _OutcomeCard extends StatelessWidget {
  final IhtPlan plan;
  final IhtResult result;
  final String? deathView;
  final ValueChanged<String?> onViewChanged;

  const _OutcomeCard({
    required this.plan,
    required this.result,
    required this.deathView,
    required this.onViewChanged,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = AppPalette.of(context);
    final deceasedName = result.deceased?.name.trim().isNotEmpty == true
        ? result.deceased!.name.trim()
        : 'the deceased';

    final scenario = result.ageAtDeath == null
        ? 'No death date set yet — enter a date of birth and an age at death for '
            'at least one owner.'
        : result.isLast
            ? 'Second death — $deceasedName dies last, aged ${result.ageAtDeath!.round()}.'
            : 'First death — $deceasedName dies'
                '${result.survivor == null ? '' : ', survived by '
                    '${result.survivor!.name.trim().isEmpty ? 'the other owner' : result.survivor!.name.trim()}'}'
                ', aged ${result.ageAtDeath!.round()}.';

    final lines = ihtOutcomeLines(plan, result);

    return _SectionCard(
      title: 'Outcome',
      // The answer stays open at the top of the page.
      collapsible: false,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ChoiceChip(
            label: const Text('First death'),
            selected: !result.isLast && result.deathsCount >= 1,
            onSelected: result.deathsCount >= 1 ? (_) => onViewChanged('first') : null,
          ),
          const SizedBox(width: 6),
          ChoiceChip(
            label: const Text('Second death'),
            selected: result.isLast && result.hasSecondDeath,
            onSelected: result.hasSecondDeath ? (_) => onViewChanged('second') : null,
          ),
        ],
      ),
      children: [
        Text(
          scenario,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            color: palette.accent,
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            // The first tile is given the most room: "Inheritance tax" is the
            // longest label of the three, and the other two are short enough to
            // give some of their width up without their own values shrinking.
            Expanded(
              flex: 5,
              child: _Kpi(
                label: 'Inheritance tax',
                value: ihtGbp(result.iht),
                emphasis: true,
                info: 'Inheritance tax is owed to HMRC on the part of the estate '
                    'that falls above the available nil-rate bands. It is due '
                    'within six months of the death, after which HMRC adds '
                    'interest, although the tax on a property and on some other '
                    'assets can be paid in instalments over ten years instead of '
                    'in one sum.',
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 4,
              child: _Kpi(
                label: 'Income tax',
                value: ihtGbp(result.pensionIncomeTax),
                info: 'A pension drawn by the beneficiaries is treated as their '
                    'income when the person who died was aged '
                    '${_rate(plan.settings.pensionIncomeTaxAge)} or over at '
                    'death. It is charged at the recipients\' '
                    '${_rate(plan.settings.beneficiaryTaxRate)}% rate. Any part '
                    'of that pension already charged to inheritance tax is not '
                    'taxed again as income.',
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 4,
              child: _Kpi(
                label: 'Total tax',
                value: ihtGbp(result.totalTax),
                info: 'The two taxes added together: inheritance tax on the '
                    'estate, plus income tax on any pension drawn by the '
                    'beneficiaries.',
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        for (final (label, value) in lines)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
        if (result.ihtOnPension > 0) ...[
          const SizedBox(height: 10),
          Text(
            '${ihtGbp(result.ihtOnPension)} of the drawn pension has already borne '
            'inheritance tax, so that part is not taxed again as income.',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ],
    );
  }
}

/// Rates read better without a trailing `.0`.
String _rate(double value) =>
    value == value.roundToDouble() ? value.toInt().toString() : value.toString();

/// The outcome ladder: the label/value rows of the breakdown, in order.
///
/// It is a function rather than an inline list so that the rule below can be
/// pinned by a test. The bands only earn a row once there is a chargeable estate
/// for them to relieve — on a fresh model a £325,000 band deducted from a £0
/// estate reads as though the band itself were a negative figure.
List<(String, String)> ihtOutcomeLines(IhtPlan plan, IhtResult result) {
  return <(String, String)>[
    ('Gross estate', ihtGbp(result.grossEstate)),
    ('Liabilities', '−${ihtGbp(result.liabilities)}'),
    if (result.chargeableGifts > 0)
      ('Chargeable gifts at this death', ihtGbp(result.chargeableGifts)),
    if (result.exemptToSpouse)
      ('Passing to the spouse — exempt', '−${ihtGbp(result.spouseExemptAmount)}'),
    ('Estate for inheritance tax', ihtGbp(result.estateForIht)),
    if (result.estateForIht > 0) ...[
      if (result.transferredNrb > 0 && result.firstDeathChargeable > 0) ...[
        ('Nil-rate band', '−${ihtGbp(result.nrbTotal)}'),
        (
          'First death\'s charges reduced the band transferred by',
          ihtGbp(result.firstDeathChargeable)
        ),
      ] else
        ('Nil-rate band', '−${ihtGbp(result.nrbTotal)}'),
      if (result.rnrbTotal > 0)
        ('Residence nil-rate band', '−${ihtGbp(result.rnrbTotal)}'),
    ],
    ('Taxable at this death', ihtGbp(result.taxable)),
    ('Inheritance tax @ ${_rate(plan.settings.ihtRate)}%', ihtGbp(result.iht)),
    if (result.pensionValue > 0)
      (
        result.pensionDrawn == 0
            ? 'Pension passes to the surviving spouse — not drawn yet'
            : result.pensionTaxable
                ? 'Pension drawn by beneficiaries (age ${result.ageAtDeath!.round()} ≥ '
                    '${_rate(plan.settings.pensionIncomeTaxAge)})'
                : 'Pension drawdown — tax free (death before '
                    '${_rate(plan.settings.pensionIncomeTaxAge)})',
        ihtGbp(result.pensionIncomeTax)
      ),
  ];
}

class _Kpi extends StatelessWidget {
  final String label;
  final String value;
  final bool emphasis;

  /// What the figure means, in plain English. Shown behind a `?` in the corner
  /// of the tile, so the tile itself stays a single number.
  final String? info;

  const _Kpi({
    required this.label,
    required this.value,
    this.emphasis = false,
    this.info,
  });

  void _explain(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(label),
        content: Text(info!),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = AppPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
      decoration: BoxDecoration(
        color: emphasis
            ? palette.accent.withValues(alpha: 0.12)
            : scheme.surface.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: emphasis
              ? palette.accent.withValues(alpha: 0.4)
              : scheme.outlineVariant,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // The label shrinks to fit rather than wrapping: a tile is a
              // single figure, and a two-line name above it just looks broken.
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
              if (info != null)
                GestureDetector(
                  onTap: () => _explain(context),
                  behavior: HitTestBehavior.opaque,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 3, bottom: 2),
                    child: Icon(
                      Icons.help_outline,
                      size: 14,
                      color: emphasis ? palette.accent : scheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w800,
                color: emphasis ? palette.accent : scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AddButton extends StatelessWidget {
  final String label;
  final VoidCallback onPressed;

  const _AddButton({required this.label, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: const Icon(Icons.add, size: 18),
      label: Text(label),
      style: OutlinedButton.styleFrom(
        foregroundColor: palette.accent,
        side: BorderSide(color: palette.accent.withValues(alpha: 0.5)),
        minimumSize: const Size.fromHeight(40),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }
}
