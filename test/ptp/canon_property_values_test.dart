import 'package:flutter_test/flutter_test.dart';
import 'package:shutterlink/ptp/canon/canon_constants.dart';
import 'package:shutterlink/ptp/canon/canon_property_values.dart';

void main() {
  test('labels the core settings', () {
    String label(int property, int value) => canonValueLabel(property, value);

    expect(label(CanonEosProperty.aperture, 0x30), 'f/5.6');
    expect(label(CanonEosProperty.aperture, 0), 'Auto');
    expect(label(CanonEosProperty.shutterSpeed, 0x10), '30"');
    expect(label(CanonEosProperty.shutterSpeed, 0x78), '1/250');
    expect(label(CanonEosProperty.shutterSpeed, 0x0C), 'Bulb');
    expect(label(CanonEosProperty.shutterSpeed, 0), 'Auto');
    expect(label(CanonEosProperty.iso, 0x48), '100');
    expect(label(CanonEosProperty.iso, 0), 'Auto');
    expect(label(CanonEosProperty.whiteBalance, 8), 'Shade');
    expect(label(CanonEosProperty.driveMode, 0x11), 'Self-timer 2 s');
    expect(label(CanonEosProperty.afMode, 1), 'Servo');
  });

  test('unknown codes and properties show in hex', () {
    expect(canonValueLabel(CanonEosProperty.aperture, 0x99), '0x99');
    expect(canonValueLabel(CanonEosProperty.shutterSpeed, 0x99), '0x99');
    expect(canonValueLabel(CanonEosProperty.iso, 0x99), '0x99');
    expect(canonValueLabel(CanonEosProperty.whiteBalance, 0x99), '0x99');
    expect(canonValueLabel(CanonEosProperty.driveMode, 0x99), '0x99');
    expect(canonValueLabel(CanonEosProperty.afMode, 0x99), '0x99');
    expect(canonValueLabel(CanonEosProperty.evfMode, 1), '0x1');
  });

  test('exposure compensation in thirds and halves of a stop', () {
    String label(int value) =>
        canonValueLabel(CanonEosProperty.exposureCompensation, value);

    expect(label(0x00), '0');
    expect(label(0x03), '+1/3');
    expect(label(0x04), '+1/2');
    expect(label(0x05), '+2/3');
    expect(label(0x08), '+1');
    expect(label(0x0B), '+1 1/3');
    expect(label(0xFD), '-1/3');
    expect(label(0xF8), '-1');
    expect(label(0xED), '-2 1/3');
    expect(label(0x28), '+5');
    expect(label(0x01), '0x1');
  });

  test('Tv and Av follow the shooting mode', () {
    const tv = CanonEosProperty.shutterSpeed;
    const av = CanonEosProperty.aperture;

    expect(canonLockedByMode(tv, CanonAeMode.program), isTrue);
    expect(canonLockedByMode(av, CanonAeMode.program), isTrue);
    expect(canonLockedByMode(tv, CanonAeMode.shutterPriority), isFalse);
    expect(canonLockedByMode(av, CanonAeMode.shutterPriority), isTrue);
    expect(canonLockedByMode(tv, CanonAeMode.aperturePriority), isTrue);
    expect(canonLockedByMode(av, CanonAeMode.aperturePriority), isFalse);
    expect(canonLockedByMode(tv, CanonAeMode.manual), isFalse);
    expect(canonLockedByMode(av, CanonAeMode.manual), isFalse);
    expect(canonLockedByMode(tv, CanonAeMode.bulb), isTrue);
    expect(canonLockedByMode(av, CanonAeMode.bulb), isFalse);
  });

  test('other properties and unknown modes are left to the allowed list', () {
    expect(canonLockedByMode(CanonEosProperty.iso, CanonAeMode.program), false);
    expect(canonLockedByMode(CanonEosProperty.shutterSpeed, 0x16), isFalse);
    expect(canonLockedByMode(CanonEosProperty.aperture, null), isFalse);
  });

  test('a shutter-speed code gives its exposure time', () {
    expect(canonShutterDuration(0x38), const Duration(seconds: 1));
    expect(canonShutterDuration(0x10), const Duration(seconds: 32));
    expect(canonShutterDuration(0x78)!.inMicroseconds, closeTo(3906, 1));
    expect(
      canonShutterDuration(0x3B)!.inMilliseconds,
      closeTo(794, 1),
      reason: 'a third of a stop below 1 s',
    );
    expect(canonShutterDuration(0x3C)!.inMilliseconds, closeTo(707, 1));
    expect(canonShutterDuration(0x3D)!.inMilliseconds, closeTo(630, 1));
    expect(canonShutterDuration(0x0C), isNull);
    expect(canonShutterDuration(0), isNull);
    expect(canonShutterDuration(0x99), isNull);
  });
}
