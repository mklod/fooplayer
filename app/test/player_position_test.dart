// Last modified: 2026-12-10--0704
import 'package:flutter_test/flutter_test.dart';
import 'package:fooplayer_app/player/player_service.dart';

void main() {
  test('position notifies a few times a second, not on every engine tick', () {
    final p = PlayerService();
    var n = 0;
    p.addListener(() => n++);
    for (var ms = 0; ms <= 1000; ms += 10) {
      p.handlePositionChange(Duration(milliseconds: ms));
    }
    expect(p.position, const Duration(seconds: 1));
    expect(n, lessThanOrEqualTo(5));
  });

  test('a backwards jump (seek, new track) notifies immediately', () {
    final p = PlayerService();
    p.handlePositionChange(const Duration(seconds: 10));
    var n = 0;
    p.addListener(() => n++);
    p.handlePositionChange(const Duration(seconds: 1));
    expect(n, 1);
  });
}
