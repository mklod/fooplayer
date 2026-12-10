// Last modified: 2026-12-10--0735
// The Duo unfolded in landscape: Now Playing must fit the screen -- art
// shrinks to the room the controls leave -- rather than becoming a scroll view
// with the transport cut off below the fold.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'phone_now_playing_page_test.dart' show pumpPage;

void main() {
  for (final size in const [Size(1000, 700), Size(900, 560), Size(1200, 760)]) {
    testWidgets('fits without scrolling at ${size.width}x${size.height}', (
      tester,
    ) async {
      await pumpPage(tester, surface: size);
      final scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(SingleChildScrollView),
          matching: find.byType(Scrollable),
        ).first,
      );
      expect(scrollable.position.maxScrollExtent, 0);
      final transport = tester.getRect(find.byKey(const Key('np-transport')));
      expect(transport.bottom, lessThanOrEqualTo(size.height));
    });
  }

  testWidgets('portrait art is still the full spec size', (tester) async {
    await pumpPage(tester, surface: const Size(390, 844));
    final seek = tester.getRect(find.byKey(const Key('np-seek')));
    expect(seek.width, greaterThan(300));
  });
}
