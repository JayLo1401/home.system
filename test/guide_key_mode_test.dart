import 'package:flutter_test/flutter_test.dart';
import 'package:home_system/data/services/launcher_service.dart';

void main() {
  test('Guide key modes keep the names HomeButtonService stores', () {
    // HomeButtonService.GUIDE_EPG / GUIDE_BLOCK / GUIDE_SYSTEM - a rename
    // would lose the user's choice (an unknown name reads as the default).
    expect(GuideKeyMode.guide.native, 'epg');
    expect(GuideKeyMode.blocked.native, 'block');
    expect(GuideKeyMode.device.native, 'system');
  });
}
