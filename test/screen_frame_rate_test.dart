import 'package:flutter_test/flutter_test.dart';
import 'package:home_system/data/repositories/settings_repository.dart';
import 'package:home_system/data/services/display_service.dart';
import 'package:home_system/features/tv/tv_providers.dart';

class _FakeDisplay extends DisplayService {
  final asked = <double>[];

  @override
  Future<double> setFrameRate(double fps) async {
    asked.add(fps);
    return fps;
  }
}

void main() {
  test('Immer 50 Hz: switched once at the start, TV changes nothing', () {
    final display = _FakeDisplay();
    final rate = ScreenFrameRate(display);
    rate.tvPlaying = true; // before the settings are read: nothing
    expect(display.asked, isEmpty);
    rate.start(mode: TvFrameRate.always, tvOn: true);
    rate.tvPlaying = false;
    rate.tvPlaying = true;
    rate.tvPlaying = false;
    expect(display.asked, [50]);
  });

  test('Beim Fernsehen: 50 Hz while a receiver channel plays', () {
    final display = _FakeDisplay();
    final rate = ScreenFrameRate(display)..start(mode: TvFrameRate.tv, tvOn: true);
    expect(display.asked, isEmpty);
    rate.tvPlaying = true;
    rate.tvPlaying = true;
    rate.tvPlaying = false;
    expect(display.asked, [50, 0]);
  });

  test('Aus, or TV off: never switched', () {
    final display = _FakeDisplay();
    final rate = ScreenFrameRate(display)..start(mode: TvFrameRate.off, tvOn: true);
    rate.tvPlaying = true;
    final noTv = ScreenFrameRate(display)..start(mode: TvFrameRate.always, tvOn: false);
    noTv.tvPlaying = true;
    expect(display.asked, isEmpty);
  });

  test('changing the setting switches right away', () {
    final display = _FakeDisplay();
    final rate = ScreenFrameRate(display)..start(mode: TvFrameRate.always, tvOn: true);
    rate.mode = TvFrameRate.off;
    rate.mode = TvFrameRate.always;
    rate.tvOn = false;
    expect(display.asked, [50, 0, 50, 0]);
  });

  test('the default is Immer 50 Hz', () {
    expect(TvViewSettings.defaults.frameRate, TvFrameRate.always);
  });
}
