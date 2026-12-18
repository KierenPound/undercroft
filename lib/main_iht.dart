import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'theme/app_theme.dart';
import 'views/iht_planner_view.dart';

/// The standalone Inheritance Tax modeller, served at iht.undercroftvault.com.
///
/// This is a second entry point beside `main.dart`, built with
/// `flutter build web -t lib/main_iht.dart`. It deliberately does none of the
/// things the app's entry point does, because the page is open to the public:
///
///   * no Supabase, so there is no account, no estate and no lock screen;
///   * no router, so the sign-in redirect in `main.dart` is never consulted;
///   * nothing is saved — the modeller falls back to its own error path, which
///     already starts a blank model and skips every autosave.
///
/// The tax rules are the app's own `IhtCalculator` and `IhtPlan`, so there is
/// only ever one copy of them.
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: IhtModellerApp()));
}

class IhtModellerApp extends StatelessWidget {
  const IhtModellerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Inheritance Tax Modeller',
      debugShowCheckedModeBanner: false,
      // Matched to the app: the modeller shows and stores dates as dd/mm/yyyy,
      // so the date picker must not fall back to the US mm/dd/yyyy order.
      locale: const Locale('en', 'GB'),
      supportedLocales: const [Locale('en', 'GB')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      // The app's default scheme, read directly rather than through
      // ThemeController: a colour preference stored on one device has no
      // meaning here, and reaching for it would pull SharedPreferences into
      // this bundle for nothing.
      theme: AppTheme.light(),
      home: const IhtPlannerView(standalone: true),
    );
  }
}
