part of 'library_screen.dart';

// The phone's new layout (plan 17, Design 2 the user picked on 2026-12-10,
// docs/mockups/17-phone-design/project/D2*.dc.html): Material You tonal
// surfaces, an app bar with Search and Settings, the places as scrolling top
// tabs, no bottom tab bar, a tonal mini player. Built in stages (plan 17
// B3-B14); until its frame is built (B4) it shows the Classic frame, so
// choosing it never leaves the phone without a working screen.

extension _MaterialPhoneScreen on _LibraryScreenState {
  Widget _materialPhoneScreen(BuildContext context) =>
      _classicPhoneScreen(context);
}
