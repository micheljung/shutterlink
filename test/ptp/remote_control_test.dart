import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shutterlink/ptp/remote_control.dart';

void main() {
  group('LiveViewHolds', () {
    test('is free until a hold is taken', () async {
      final holds = LiveViewHolds();
      expect(holds.isHeld, isFalse);
      await holds.released;
    });

    test('overlapping holds release only when all are released', () async {
      final holds = LiveViewHolds();
      final first = holds.hold();
      final second = holds.hold();
      var released = false;
      unawaited(holds.released.then((_) => released = true));

      first();
      await pumpEventQueue();
      expect(holds.isHeld, isTrue);
      expect(released, isFalse);

      second();
      await pumpEventQueue();
      expect(holds.isHeld, isFalse);
      expect(released, isTrue);
    });

    test('releasing twice does not free another hold', () {
      final holds = LiveViewHolds();
      final first = holds.hold();
      holds.hold();

      first();
      first();

      expect(holds.isHeld, isTrue);
    });

    test('a later hold waits again', () async {
      final holds = LiveViewHolds();
      holds.hold()();
      final release = holds.hold();
      var released = false;
      unawaited(holds.released.then((_) => released = true));
      await pumpEventQueue();
      expect(released, isFalse);

      release();
      await pumpEventQueue();
      expect(released, isTrue);
    });
  });

  test('normalized geometry compares by value', () {
    double half() => 0.5;

    expect(NormalizedPoint(half(), 0.75), NormalizedPoint(half(), 0.75));
    expect(NormalizedPoint(half(), 0.75), isNot(NormalizedPoint(0.75, half())));
    expect(NormalizedPoint.center, NormalizedPoint(half(), half()));
    expect(
      NormalizedRect(0.1, 0.2, 0.3, half()),
      NormalizedRect(0.1, 0.2, 0.3, half()),
    );
    expect(
      NormalizedRect(0.1, 0.2, 0.3, half()),
      isNot(NormalizedRect(0.2, 0.1, 0.3, half())),
    );
    expect(() => NormalizedPoint(1.5, 0), throwsA(isA<AssertionError>()));
    expect(
      () => NormalizedRect(0.8, 0, 0.3, 0.1),
      throwsA(isA<AssertionError>()),
    );
  });

  test('setting states compare by value', () {
    const iso = RemoteSettingValue(0x48, '100');
    expect(
      const RemoteSettingState(
        setting: RemoteSetting.iso,
        value: iso,
        allowed: [iso],
        locked: true,
      ),
      const RemoteSettingState(
        setting: RemoteSetting.iso,
        value: RemoteSettingValue(0x48, '100'),
        allowed: [iso],
        locked: true,
      ),
    );
  });
}
