import 'package:flutter_test/flutter_test.dart';
import 'package:undercroft/models/iht_plan.dart';
import 'package:undercroft/services/iht_calculator.dart';
import 'package:undercroft/views/iht_planner_view.dart';

/// The outcome ladder is drawn by both the app and the published page
/// (`site/iht-dashboard.html`), which is why the rows live in a plain function:
/// what they contain can be checked here without pumping the page.
void main() {
  List<(String, String)> linesFor(IhtPlan plan) =>
      ihtOutcomeLines(plan, IhtCalculator.compute(plan));

  String? valueOf(List<(String, String)> lines, String label) {
    for (final line in lines) {
      if (line.$1 == label) return line.$2;
    }
    return null;
  }

  test('a fresh model lists no bands, because there is nothing to relieve', () {
    final lines = linesFor(IhtPlan.fresh());

    expect(valueOf(lines, 'Estate for inheritance tax'), '£0');
    expect(valueOf(lines, 'Nil-rate band'), isNull);
    expect(valueOf(lines, 'Residence nil-rate band'), isNull);
    // The ladder still runs to the end, so the outcome reads as zero rather
    // than as unfinished.
    expect(valueOf(lines, 'Taxable at this death'), '£0');
    expect(valueOf(lines, 'Inheritance tax @ 40%'), '£0');
  });

  test('a chargeable estate brings the band rows back', () {
    final plan = IhtPlan.fresh();
    plan.residences = [IhtAsset(id: 'r', name: 'Home', value: 700000)];
    // The default is that a first death passes to the spouse, which would leave
    // nothing chargeable; this is the estate that is actually taxed.
    plan.settings.estateToSpouse = false;

    final lines = linesFor(plan);

    expect(valueOf(lines, 'Estate for inheritance tax'), '£700,000');
    expect(valueOf(lines, 'Nil-rate band'), '−£325,000');
    expect(valueOf(lines, 'Residence nil-rate band'), '−£175,000');
    expect(valueOf(lines, 'Taxable at this death'), '£200,000');
  });
}
