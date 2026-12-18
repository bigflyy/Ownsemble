// How the live phone checks reach a place (plan 17 B4): the top tabs
// (chip-<page>) with Search and Settings at their end. Each check passes its
// own tapKey, which waits after the tap.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A check's tap on the widget with a key, waiting after it.
typedef TapKey = Future<void> Function(WidgetTester tester, String key);

bool _shows(String key) => find.byKey(ValueKey(key)).evaluate().isNotEmpty;

/// Back out of Settings, Search or a place opened from a
/// tab until the top tabs show.
Future<void> _backToTopTabs(WidgetTester tester, TapKey tapKey) async {
  for (var i = 0; i < 6 && !_shows('phone-tabs'); i++) {
    if (_shows('phone-back')) {
      await tapKey(tester, 'phone-back');
    } else {
      // A page pushed over the library has no phone-back (the scan page
      // under "Your library is here" after a join): Android's Back leaves it.
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }
  }
}

/// Opens a page of the library by its chip's key ('songs', 'favorites',
/// 'playlists', ...): its top tab.
Future<void> openPhonePage(
  WidgetTester tester,
  TapKey tapKey,
  String page,
) async {
  await _backToTopTabs(tester, tapKey);
  await tapKey(tester, 'chip-$page');
}

/// Opens the Songs list.
Future<void> openPhoneSongs(WidgetTester tester, TapKey tapKey) =>
    openPhonePage(tester, tapKey, 'songs');

/// Opens Search with its box ready for text (key phone-search).
Future<void> openPhoneSearch(WidgetTester tester, TapKey tapKey) async {
  await _backToTopTabs(tester, tapKey);
  await tapKey(tester, 'phone-open-search');
}

/// Opens Settings: its gear is at the end of the top tabs.
Future<void> openPhoneSettings(WidgetTester tester, TapKey tapKey) async {
  await _backToTopTabs(tester, tapKey);
  await tapKey(tester, 'phone-settings');
}

/// Opens Settings' devices part: Settings shows groups, so its Devices group
/// is opened too.
Future<void> openPhoneDevices(WidgetTester tester, TapKey tapKey) async {
  await openPhoneSettings(tester, tapKey);
  await tester.pump(const Duration(milliseconds: 400));
  if (_shows('settings-group-devices')) {
    await tapKey(tester, 'settings-group-devices');
  }
}
