import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_system/core/dashboard_providers.dart';
import 'package:home_system/core/providers.dart';
import 'package:home_system/data/db/database.dart';
import 'package:home_system/data/repositories/settings_repository.dart';
import 'package:home_system/data/services/display_service.dart';

/// What the native side (StartVolume.kt) is told.
class _FakeDisplay extends DisplayService {
  final sent = <StartVolume>[];

  @override
  Future<void> setStartVolume({required bool on, required int percent}) async => sent.add((on: on, percent: percent));
}

void main() {
  late AppDatabase db;
  late SettingsRepository repo;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = SettingsRepository(db);
  });
  tearDown(() => db.close());

  test('off by default, never full', () async {
    final v = await repo.getStartVolume();
    expect(v.on, isFalse);
    expect(v.percent, 40);
  });

  test('keeps the volume while switched off, a broken value reads as the default', () async {
    await repo.setStartVolume((on: true, percent: 25));
    expect(await repo.getStartVolume(), (on: true, percent: 25));
    await repo.setStartVolume((on: false, percent: 25));
    expect(await repo.getStartVolume(), (on: false, percent: 25));
    await db.setSetting('start_volume_percent', 'x');
    expect((await repo.getStartVolume()).percent, 40);
  });

  test('is passed on to the native side when read and when changed, 0 to 100', () async {
    await repo.setStartVolume((on: true, percent: 95));
    final display = _FakeDisplay();
    final c = ProviderContainer(overrides: [
      settingsRepositoryProvider.overrideWithValue(repo),
      displayServiceProvider.overrideWithValue(display),
    ]);
    addTearDown(c.dispose);
    c.listen(startVolumeProvider, (_, _) {});
    await pumpEventQueue();
    expect(c.read(startVolumeProvider), (on: true, percent: 95));
    final notifier = c.read(startVolumeProvider.notifier);
    await notifier.set(percent: 105);
    await notifier.set(percent: -5);
    await notifier.set(on: false);
    expect(display.sent, [
      (on: true, percent: 95),
      (on: true, percent: 100),
      (on: true, percent: 0),
      (on: false, percent: 0),
    ]);
  });
}
