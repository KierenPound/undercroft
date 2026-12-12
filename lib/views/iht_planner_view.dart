import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/iht_plan.dart';
import '../repositories/about_you_repository.dart';
import '../repositories/iht_scenario_repository.dart';
import '../services/estate_service.dart';
import '../services/iht_calculator.dart';
import '../theme/app_palette.dart';

/// The Inheritance Tax & Income Tax Modeller, as an app page.
///
/// This is the app's half of `site/iht-dashboard.html`: same document shape,
/// same rules, and the same model (`lib/services/iht_calculator.dart`) that the
/// tests pin. The page loads its document from `localStorage`; this loads it
/// from Supabase and autosaves it back.
class IhtPlannerView extends ConsumerStatefulWidget {
  const IhtPlannerView({super.key});

  @override
  ConsumerState<IhtPlannerView> createState() => _IhtPlannerViewState();
}

enum _SaveState { saved, saving, failed }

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

  _SaveState _saveState = _SaveState.saved;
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
    // A pending write would otherwise be lost by leaving the page mid-edit.
    if (_saveState == _SaveState.saving) unawaited(_write());
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final repository = ref.read(ihtScenarioRepositoryProvider);
      final estateId = await ref.read(estateIdProvider.future);
      final plan = await ref.read(ihtPlanProvider.future);
      // A plan that has never been saved has no names in it yet, and the estate
      // already knows who its owners are from `about_you`, so start from those.
      if (plan.updatedAt == null) await _seedOwnerNames(plan);
      if (!mounted) return;
      setState(() {
        _repository = repository;
        _estateId = estateId;
        _plan = plan;
        // A plan that has never been saved has no updatedAt, so there is
        // nothing to say "saved" about yet.
        _saveState = plan.updatedAt == null ? _SaveState.saving : _SaveState.saved;
      });
      // A brand-new plan has no row yet, so give it one straight away rather
      // than waiting for the first edit.
      if (plan.updatedAt == null && estateId.isNotEmpty) _write();
    } catch (_) {
      if (!mounted) return;
      setState(() => _plan = IhtPlan.fresh());
    }
  }

  /// Names the owners from the estate's saved identity records.
  ///
  /// Only ever called for a plan that has never been saved, so it can only fill
  /// a blank; a plan already in the database keeps whatever it holds. A failed
  /// lookup is left silent — the names are editable, so the worst case is
  /// typing what would have been filled in.
  Future<void> _seedOwnerNames(IhtPlan plan) async {
    try {
      final records = await ref.read(aboutYouListProvider.future);
      ihtSeedOwnerNames(plan, records.map((record) => record.fullName).toList());
    } catch (_) {}
  }

  /// Every edit lands here. The row that made the change has already written it
  /// into the document; this only schedules the write, so typing does not fire
  /// a request per keystroke.
  void _scheduleSave() {
    _debounce?.cancel();
    if (mounted) setState(() => _saveState = _SaveState.saving);
    _debounce = Timer(const Duration(milliseconds: 700), _write);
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
      if (mounted) setState(() => _saveState = _SaveState.saved);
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
        title: const Text('Start a new plan?'),
        content: const Text(
          'This clears every figure on the page. Anything you have already '
          'saved to this estate is replaced by the blank plan.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Start again', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _plan = IhtPlan.fresh();
      _deathView = null;
    });
    await _write();
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plan;
    return Scaffold(
      appBar: AppBar(
        title: const Text('IHT Modeller'),
        backgroundColor: Theme.of(context).colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        actions: [
          if (plan != null) _SaveChip(state: _saveState),
          const SizedBox(width: 8),
          PopupMenuButton<String>(
            tooltip: 'More',
            onSelected: (value) {
              if (value == 'new') unawaited(_newPlan());
            },
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'new', child: Text('Start a new plan')),
            ],
          ),
        ],
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: AppPalette.of(context).backgroundGradient,
        ),
        child: plan == null
            ? const Center(child: CircularProgressIndicator())
            : _buildBody(plan),
      ),
    );
  }

  Widget _buildBody(IhtPlan plan) {
    final result = IhtCalculator.compute(plan, deathView: _deathView);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // How to use it, folded away. An open explanation on top would push the
        // outcome, and the ages under it, past the first screen.
        const _IntroCard(),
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

class _SaveChip extends StatelessWidget {
  final _SaveState state;

  const _SaveChip({required this.state});

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final (label, icon) = switch (state) {
      _SaveState.saving => ('Saving…', Icons.sync),
      _SaveState.saved => ('Saved', Icons.cloud_done_outlined),
      _SaveState.failed => ('Not saved', Icons.cloud_off),
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          icon,
          size: 15,
          color: state == _SaveState.failed
              ? Colors.red
              : palette.accent,
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: state == _SaveState.failed
                ? Colors.red
                : Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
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
  const _IntroCard();

  static const List<(String, String)> _steps = [
    (
      'Name the owners',
      'with their dates of birth and the age each is expected to die. The '
          'outcome follows as you type, and the age at death is the figure to '
          'try out — change it and watch the tax move.'
    ),
    (
      'Add what the estate holds',
      '— homes, cars and savings, and each person\'s pension pots. A pot is '
          'either paid to the beneficiaries at its owner\'s death, or passes to '
          'a spouse and comes out at the second death.'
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
        Text(
          'Everything is saved to this estate as you type — there is nothing to '
          'press.',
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
              Text(
                widget.title,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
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

  const _PlanField({
    this.label,
    required this.hint,
    required this.value,
    required this.onChanged,
    this.numeric = false,
    this.styleAsMoney = false,
    this.showDatePicker = false,
    this.compact = false,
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
            fontSize: widget.compact ? 14 : 15,
            fontWeight: FontWeight.w600,
            color: widget.styleAsMoney ? AppPalette.of(context).accent : scheme.onSurface,
          ),
          decoration: InputDecoration(
            hintText: widget.hint,
            prefixText: widget.styleAsMoney ? '£' : null,
            isDense: true,
            border: const OutlineInputBorder(),
            contentPadding: EdgeInsets.symmetric(
              horizontal: widget.compact ? 8 : 10,
              vertical: widget.compact ? 10 : 12,
            ),
            suffixIcon: widget.showDatePicker
                ? IconButton(
                    icon: const Icon(Icons.calendar_today_outlined, size: 17),
                    tooltip: 'Pick a date',
                    padding: widget.compact ? EdgeInsets.zero : null,
                    visualDensity:
                        widget.compact ? VisualDensity.compact : null,
                    onPressed: _pickDate,
                  )
                : null,
            suffixIconConstraints: widget.compact
                ? const BoxConstraints(minWidth: 34, minHeight: 34)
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
    return _SectionCard(
      title: 'Owners',
      subtitle: 'Who the estate belongs to, and roughly when each dies',
      // Kept open below the Outcome, so the names and death ages are in view
      // alongside the figures they produced.
      collapsible: false,
      summary: plan.owners.isEmpty
          ? null
          : plan.owners
              .map((o) => o.name.trim().isEmpty ? '(unnamed)' : o.name.trim())
              .join(' & '),
      children: [
        for (var i = 0; i < plan.owners.length; i++) ...[
          if (i > 0) const SizedBox(height: 16),
          _OwnerBlock(
            key: ValueKey(plan.owners[i].id),
            owner: plan.owners[i],
            onRemove: () {
              plan.owners.removeAt(i);
              onStructureChanged();
            },
            onChanged: onChanged,
            onStructureChanged: onStructureChanged,
          ),
        ],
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

class _OwnerBlock extends StatelessWidget {
  final IhtOwner owner;
  final VoidCallback onRemove;
  final VoidCallback onChanged;
  final VoidCallback onStructureChanged;

  const _OwnerBlock({
    super.key,
    required this.owner,
    required this.onRemove,
    required this.onChanged,
    required this.onStructureChanged,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final deathDate = IhtCalculator.deathDateFor(owner);
    final ageNow = IhtCalculator.ageFromDateOfBirth(owner.dateOfBirth);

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
          // Name, birth and death age on one row. The owners summary above already
          // carries each full name, so a first name is enough here and the row
          // stops the card running long at phone width.
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: _PlanField(
                  label: 'Name',
                  hint: 'First name',
                  value: owner.name,
                  compact: true,
                  onChanged: (text) => owner.name = text,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 5,
                child: _PlanField(
                  label: 'Date of birth',
                  hint: 'dd/mm/yyyy',
                  value: owner.dateOfBirth,
                  compact: true,
                  showDatePicker: true,
                  onChanged: (iso) {
                    owner.dateOfBirth = iso;
                    onChanged();
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: _PlanField(
                  label: 'Age at death',
                  hint: 'Age',
                  value: owner.ageAtDeath,
                  compact: true,
                  numeric: true,
                  onChanged: (text) {
                    owner.ageAtDeath = ihtToAmount(text);
                    onChanged();
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Builder(
                  builder: (context) {
                    final parts = <String>[
                      if (ageNow != null) 'Aged $ageNow now',
                      if (deathDate != null)
                        'Death ${deathDate.day.toString().padLeft(2, '0')}/'
                            '${deathDate.month.toString().padLeft(2, '0')}/'
                            '${deathDate.year}',
                    ];
                    return Text(
                      parts.isEmpty
                          ? 'Enter a date of birth and an age at death to date this death.'
                          : parts.join(' · '),
                      style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                    );
                  },
                ),
              ),
              IconButton(
                tooltip: 'Remove this owner',
                icon: const Icon(Icons.remove_circle_outline, size: 20),
                visualDensity: VisualDensity.compact,
                onPressed: onRemove,
              ),
            ],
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
            hint: '£ value',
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
                  hint: '£ value',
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

    return _SectionCard(
      title: 'Assumptions',
      subtitle: 'The bands and rates the estimate uses',
      children: [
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
            const SizedBox(width: 10),
            Expanded(
              child: _PlanField(
                label: 'Beneficiary rate %',
                hint: '40',
                value: settings.beneficiaryTaxRate,
                numeric: true,
                onChanged: (text) {
                  settings.beneficiaryTaxRate = ihtToAmount(text) ?? 0;
                  onChanged();
                },
              ),
            ),
          ],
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

    final lines = <(String, String)>[
      ('Gross estate', ihtGbp(result.grossEstate)),
      ('Liabilities', '−${ihtGbp(result.liabilities)}'),
      if (result.chargeableGifts > 0)
        ('Chargeable gifts at this death', ihtGbp(result.chargeableGifts)),
      if (result.exemptToSpouse)
        ('Passing to the spouse — exempt', '−${ihtGbp(result.spouseExemptAmount)}'),
      ('Estate for inheritance tax', ihtGbp(result.estateForIht)),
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

    return _SectionCard(
      title: 'Outcome',
      subtitle: 'What this plan is estimated to cost',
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
            Expanded(
              child: _Kpi(
                label: 'Inheritance tax',
                value: ihtGbp(result.iht),
                emphasis: true,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _Kpi(
                label: 'Pension income tax',
                value: ihtGbp(result.pensionIncomeTax),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _Kpi(label: 'Total tax', value: ihtGbp(result.totalTax)),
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

  /// Rates read better without a trailing `.0`.
  static String _rate(double value) =>
      value == value.roundToDouble() ? value.toInt().toString() : value.toString();
}

class _Kpi extends StatelessWidget {
  final String label;
  final String value;
  final bool emphasis;

  const _Kpi({required this.label, required this.value, this.emphasis = false});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = AppPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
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
          Text(
            label,
            style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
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
