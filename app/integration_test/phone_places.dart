// How the live phone checks reach a place, in either phone layout (plan 17
// B4): Classic's bottom tabs (tab-library, tab-search, then a chip) or the
// new layout's top tabs (chip-<page>) with Search and Settings in its app
// bar. Each check passes its own tapKey, which waits after the tap.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A check's tap on the widget with a key, waiting after it.
typedef TapKey = Future<void> Function(WidgetTester tester, String key);

bool _shows(String key) => find.byKey(ValueKey(key)).evaluate().isNotEmpty;

/// Whether the phone shows Classic's bottom tabs.
bool get classicPhoneLayout => _shows('tab-library');

/// In the new layout: Back out of Settings, Search or a place opened from a
/// tab until the top tabs show.
Future<void> _backToTopTabs(WidgetTester tester, TapKey tapKey) async {
  for (var i = 0; i < 6 && !_shows('phone-tabs'); i++) {
    await tapKey(tester, 'phone-back');
  }
}

/// Opens a page of the library by its chip's key ('songs', 'favorites',
/// 'playlists', ...): Classic's Library tab and its chip, or the new
/// layout's top tab.
Future<void> openPhonePage(
  WidgetTester tester,
  TapKey tapKey,
  String page,
) async {
  if (classicPhoneLayout) {
    await tapKey(tester, 'tab-library');
  } else {
    await _backToTopTabs(tester, tapKey);
  }
  await tapKey(tester, 'chip-$page');
}

/// Opens the Songs list.
Future<void> openPhoneSongs(WidgetTester tester, TapKey tapKey) =>
    openPhonePage(tester, tapKey, 'songs');

/// Opens Search with its box ready for text (key phone-search in both).
Future<void> openPhoneSearch(WidgetTester tester, TapKey tapKey) async {
  if (classicPhoneLayout) {
    await tapKey(tester, 'tab-search');
    return;
  }
  await _backToTopTabs(tester, tapKey);
  await tapKey(tester, 'phone-open-search');
}

/// Opens Settings: Classic's gear is on the Library tab; the new layout's in
/// its app bar.
Future<void> openPhoneSettings(WidgetTester tester, TapKey tapKey) async {
  if (classicPhoneLayout) {
    await tapKey(tester, 'tab-library');
  } else {
    await _backToTopTabs(tester, tapKey);
  }
  await tapKey(tester, 'phone-settings');
}

/// Opens Settings' devices part: the new layout shows Settings as groups,
/// so its Devices group is opened too; Classic shows it on the page.
Future<void> openPhoneDevices(WidgetTester tester, TapKey tapKey) async {
  await openPhoneSettings(tester, tapKey);
  await tester.pump(const Duration(milliseconds: 400));
  if (_shows('settings-group-devices')) {
    await tapKey(tester, 'settings-group-devices');
  }
}
