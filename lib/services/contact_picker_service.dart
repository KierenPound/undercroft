import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:material_ui/material_ui.dart';

import '../utils/log.dart';

/// A device contact reduced to the three fields UnderCroft's forms care about.
///
/// Each value is null when the chosen contact had nothing for that field, so a
/// caller can tell "this contact has no email" apart from "empty string" and
/// avoid clearing text the user had already typed.
class PickedContact {
  final String? name;
  final String? phone;
  final String? email;

  const PickedContact({this.name, this.phone, this.email});
}

/// Wraps the operating system's native "pick one contact" UI so a form can pull
/// in a person's name, phone and email without asking for access to the whole
/// address book.
///
/// * iOS — `CNContactPickerViewController`
/// * Android — the `ContactsContract` contact-picker intent
///
/// Both run out of process and hand back only the single record the user tapped,
/// so no permission dialog is shown and no usage-description string is needed.
///
/// Deliberately free of any one screen's state, so other forms can reuse it.
class ContactPickerService {
  const ContactPickerService();

  /// Whether the current platform has a native, permissionless contact picker
  /// of the kind this service drives. True on iOS and Android; false on web
  /// and desktop, where [ContactImportButton] hides itself.
  static bool get isSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  /// Opens the picker in single-contact mode and returns the chosen person's
  /// name / phone / email, or null if the user cancelled.
  ///
  /// When the chosen contact carries more than one phone number or email address
  /// a bottom sheet asks which to use. Platform errors are logged and surfaced
  /// as a neutral snackbar, then reported as null so the caller leaves the form
  /// exactly as the user had it.
  Future<PickedContact?> pick(BuildContext context) async {
    final Contact? contact;
    try {
      contact = await FlutterContacts.native.showPicker();
    } catch (error, stackTrace) {
      logDebug('Contact picker failed to open: $error\n$stackTrace');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text("Couldn't open your contacts. Please try again."),
          ),
        );
      }
      return null;
    }

    // The user backed out of the picker: dismiss quietly.
    if (contact == null) return null;

    // The screen may have gone away while the picker was open, in which case
    // there is nothing left to fill in.
    if (!context.mounted) return null;

    final phones = _cleanList(contact.phones.map((phone) => phone.number));
    final emails = _cleanList(contact.emails.map((email) => email.address));

    // Dismissing a chooser sheet cancels the whole import, so we never half-fill
    // the form with a value the user did not pick.
    final phone = await _resolve(context, 'phone number', Icons.phone, phones);
    if (phones.length > 1 && phone == null) return null;

    if (!context.mounted) return null;
    final email =
        await _resolve(context, 'email address', Icons.email_outlined, emails);
    if (emails.length > 1 && email == null) return null;

    return PickedContact(
      name: _clean(contact.displayName),
      phone: phone,
      email: email,
    );
  }

  /// Nothing present means no value; a single value needs no prompting; several
  /// open the chooser sheet. Returns null when the user dismisses the sheet.
  Future<String?> _resolve(
    BuildContext context,
    String label,
    IconData icon,
    List<String> options,
  ) {
    if (options.isEmpty) return Future.value(null);
    if (options.length == 1) return Future.value(options.first);
    if (!context.mounted) return Future.value(null);
    return _choose(context, label, icon, options);
  }

  Future<String?> _choose(
    BuildContext context,
    String label,
    IconData icon,
    List<String> options,
  ) {
    return showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'Choose a $label',
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
            ),
            for (final option in options)
              ListTile(
                leading: Icon(icon),
                title: Text(option),
                onTap: () => Navigator.of(sheetContext).pop(option),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  List<String> _cleanList(Iterable<String?> raw) => raw
      .map((value) => value?.trim() ?? '')
      .where((value) => value.isNotEmpty)
      .toList();

  String? _clean(String? value) {
    final trimmed = value?.trim() ?? '';
    return trimmed.isEmpty ? null : trimmed;
  }
}

/// The "Import from Contacts" button shared by the app's contact-style forms.
///
/// Renders nothing on platforms whose operating system has no native contact
/// picker (web and desktop), so a form can include it unconditionally and it
/// simply disappears wherever the import would not work.
class ContactImportButton extends StatelessWidget {
  /// Accent colour, matched to the form the button sits in.
  final Color tint;

  final VoidCallback onPressed;

  const ContactImportButton({
    super.key,
    required this.tint,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    if (!ContactPickerService.isSupported) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          onPressed: onPressed,
          icon: const Icon(Icons.contacts, size: 18),
          label: const Text('Import from Contacts'),
          style: OutlinedButton.styleFrom(
            foregroundColor: tint,
            side: BorderSide(color: tint.withValues(alpha: 0.5)),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
      ),
    );
  }
}
