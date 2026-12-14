import 'dart:math' show pow;

import 'canon_constants.dart';

// Canon EOS property values and their labels, after libgphoto2's
// `config.c` tables. Codes not listed show in hex.

const _apertures = {
  0x08: '1.0',
  0x0B: '1.1',
  0x0C: '1.2',
  0x0D: '1.2',
  0x10: '1.4',
  0x13: '1.6',
  0x14: '1.8',
  0x15: '1.8',
  0x18: '2.0',
  0x1B: '2.2',
  0x1C: '2.5',
  0x1D: '2.5',
  0x20: '2.8',
  0x23: '3.2',
  0x24: '3.5',
  0x25: '3.5',
  0x28: '4.0',
  0x2B: '4.5',
  0x2C: '4.5',
  0x2D: '5.0',
  0x30: '5.6',
  0x33: '6.3',
  0x34: '6.7',
  0x35: '7.1',
  0x38: '8.0',
  0x3B: '9.0',
  0x3C: '9.5',
  0x3D: '10',
  0x40: '11',
  0x43: '13',
  0x44: '13',
  0x45: '14',
  0x48: '16',
  0x4B: '18',
  0x4C: '19',
  0x4D: '20',
  0x50: '22',
  0x53: '25',
  0x54: '27',
  0x55: '29',
  0x58: '32',
  0x5B: '36',
  0x5C: '38',
  0x5D: '40',
  0x60: '45',
  0x63: '51',
  0x64: '54',
  0x65: '57',
  0x68: '64',
  0x6B: '72',
  0x6C: '76',
  0x6D: '80',
  0x70: '91',
};

const _shutterSpeeds = {
  _bulbTv: 'Bulb',
  0x10: '30"',
  0x13: '25"',
  0x14: '20"',
  0x15: '20"',
  0x18: '15"',
  0x1B: '13"',
  0x1C: '10"',
  0x1D: '10"',
  0x20: '8"',
  0x23: '6"',
  0x24: '6"',
  0x25: '5"',
  0x28: '4"',
  0x2B: '3"2',
  0x2C: '3"',
  0x2D: '2"5',
  0x30: '2"',
  0x33: '1"6',
  0x34: '1"5',
  0x35: '1"3',
  0x38: '1"',
  0x3B: '0"8',
  0x3C: '0"7',
  0x3D: '0"6',
  0x40: '0"5',
  0x43: '0"4',
  0x44: '0"3',
  0x45: '0"3',
  0x48: '1/4',
  0x4B: '1/5',
  0x4C: '1/6',
  0x4D: '1/6',
  0x50: '1/8',
  0x53: '1/10',
  0x54: '1/10',
  0x55: '1/13',
  0x58: '1/15',
  0x5B: '1/20',
  0x5C: '1/20',
  0x5D: '1/25',
  0x60: '1/30',
  0x63: '1/40',
  0x64: '1/45',
  0x65: '1/50',
  0x68: '1/60',
  0x6B: '1/80',
  0x6C: '1/90',
  0x6D: '1/100',
  0x70: '1/125',
  0x73: '1/160',
  0x74: '1/180',
  0x75: '1/200',
  0x78: '1/250',
  0x7B: '1/320',
  0x7C: '1/350',
  0x7D: '1/400',
  0x80: '1/500',
  0x83: '1/640',
  0x84: '1/750',
  0x85: '1/800',
  0x88: '1/1000',
  0x8B: '1/1250',
  0x8C: '1/1500',
  0x8D: '1/1600',
  0x90: '1/2000',
  0x93: '1/2500',
  0x94: '1/3000',
  0x95: '1/3200',
  0x98: '1/4000',
  0x9B: '1/5000',
  0x9C: '1/6000',
  0x9D: '1/6400',
  0xA0: '1/8000',
};

const _isos = {
  0x28: '6',
  0x30: '12',
  0x38: '25',
  0x40: '50',
  0x43: '64',
  0x45: '80',
  0x48: '100',
  0x4B: '125',
  0x4D: '160',
  0x50: '200',
  0x53: '250',
  0x55: '320',
  0x58: '400',
  0x5B: '500',
  0x5D: '640',
  0x60: '800',
  0x63: '1000',
  0x65: '1250',
  0x68: '1600',
  0x6B: '2000',
  0x6D: '2500',
  0x70: '3200',
  0x73: '4000',
  0x75: '5000',
  0x78: '6400',
  0x7B: '8000',
  0x7D: '10000',
  0x80: '12800',
  0x83: '16000',
  0x85: '20000',
  0x88: '25600',
  0x8B: '32000',
  0x8D: '40000',
  0x90: '51200',
  0x98: '102400',
};

const _whiteBalances = {
  0: 'Auto',
  1: 'Daylight',
  2: 'Cloudy',
  3: 'Tungsten',
  4: 'Fluorescent',
  5: 'Flash',
  6: 'Custom',
  8: 'Shade',
  9: 'Kelvin',
  10: 'PC-1',
  11: 'PC-2',
  12: 'PC-3',
  15: 'Custom 2',
  16: 'Custom 3',
  18: 'Custom 4',
  19: 'Custom 5',
  20: 'PC-4',
  21: 'PC-5',
  23: 'Auto (white)',
};

const _driveModes = {
  0x00: 'Single',
  0x01: 'Continuous',
  0x04: 'Continuous high',
  0x05: 'Continuous low',
  0x06: 'Single silent',
  0x07: 'Self-timer continuous',
  0x10: 'Self-timer 10 s',
  0x11: 'Self-timer 2 s',
  0x12: 'Continuous high+',
  0x13: 'Silent single',
  0x14: 'Silent continuous',
  0x15: 'Silent continuous high',
  0x16: 'Silent continuous low',
};

const _afModes = {0: 'One-Shot', 1: 'Servo', 2: 'AI Focus', 3: 'Manual'};

/// 0xD105 values.
abstract final class CanonAeMode {
  static const program = 0;
  static const shutterPriority = 1;
  static const aperturePriority = 2;
  static const manual = 3;
  static const bulb = 4;
}

/// The modes whose rule for Tv and Av is known; the camera's allowed lists
/// decide in every other mode.
const _tvByMode = {
  CanonAeMode.program: false,
  CanonAeMode.shutterPriority: true,
  CanonAeMode.aperturePriority: false,
  CanonAeMode.manual: true,
  CanonAeMode.bulb: false,
};
const _avByMode = {
  CanonAeMode.program: false,
  CanonAeMode.shutterPriority: false,
  CanonAeMode.aperturePriority: true,
  CanonAeMode.manual: true,
  CanonAeMode.bulb: true,
};

const _autoValue = 0;
const _eighthsPerStop = 8;
const _signedByteRange = 0x100;
const _maxSignedByte = 0x7F;
const _thirdStop = 3;
const _halfStop = 4;
const _twoThirdsStop = 5;
const _oneSecondTv = 0x38;
const _bulbTv = 0x0C;

String _hex(int value) => '0x${value.toRadixString(16)}';

/// The label of [value] for one of the core [CanonEosProperty] settings.
String canonValueLabel(int property, int value) => switch (property) {
  CanonEosProperty.aperture when value == _autoValue => 'Auto',
  CanonEosProperty.aperture =>
    _apertures[value] == null ? _hex(value) : 'f/${_apertures[value]}',
  CanonEosProperty.shutterSpeed when value == _autoValue => 'Auto',
  CanonEosProperty.shutterSpeed => _shutterSpeeds[value] ?? _hex(value),
  CanonEosProperty.iso when value == _autoValue => 'Auto',
  CanonEosProperty.iso => _isos[value] ?? _hex(value),
  CanonEosProperty.exposureCompensation => _exposureCompensation(value),
  CanonEosProperty.whiteBalance => _whiteBalances[value] ?? _hex(value),
  CanonEosProperty.driveMode => _driveModes[value] ?? _hex(value),
  CanonEosProperty.afMode => _afModes[value] ?? _hex(value),
  _ => _hex(value),
};

/// A signed byte in eighths of a stop, with thirds and halves as Canon
/// encodes them: 0x03 is +1/3, 0x04 +1/2, 0x05 +2/3.
String _exposureCompensation(int value) {
  final byte = value & 0xFF;
  final signed = byte > _maxSignedByte ? byte - _signedByteRange : byte;
  if (signed == 0) {
    return '0';
  }
  final magnitude = signed.abs();
  final stops = magnitude ~/ _eighthsPerStop;
  final fraction = switch (magnitude % _eighthsPerStop) {
    0 => '',
    _thirdStop => '1/3',
    _halfStop => '1/2',
    _twoThirdsStop => '2/3',
    _ => null,
  };
  if (fraction == null) {
    return _hex(value);
  }
  final parts = [if (stops > 0) '$stops', if (fraction.isNotEmpty) fraction];
  return '${signed < 0 ? '-' : '+'}${parts.join(' ')}';
}

/// Whether [aeMode] (0xD105) fixes [property]: Tv outside Tv and M, Av
/// outside Av, M and Bulb. False for other properties and unknown modes.
bool canonLockedByMode(int property, int? aeMode) {
  final rule = switch (property) {
    CanonEosProperty.shutterSpeed => _tvByMode[aeMode],
    CanonEosProperty.aperture => _avByMode[aeMode],
    _ => null,
  };
  return rule == false;
}

/// The exposure time a shutter-speed code stands for: eighths of a stop
/// from 1 s, with Canon's third and half steps. Null for Auto, Bulb and
/// codes outside the table.
Duration? canonShutterDuration(int value) {
  if (!_shutterSpeeds.containsKey(value) || value == _bulbTv) {
    return null;
  }
  final stops = value ~/ _eighthsPerStop - _oneSecondTv ~/ _eighthsPerStop;
  final fraction = switch (value % _eighthsPerStop) {
    _thirdStop => 1 / 3,
    _halfStop => 1 / 2,
    _twoThirdsStop => 2 / 3,
    _ => 0.0,
  };
  final seconds = pow(2, -(stops + fraction)).toDouble();
  return Duration(
    microseconds: (seconds * Duration.microsecondsPerSecond).round(),
  );
}
