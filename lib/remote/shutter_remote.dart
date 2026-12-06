import 'dart:async';

import 'package:equatable/equatable.dart';

enum RemoteLink {
  disconnected,
  connecting,

  /// Waiting for the user to confirm Android's pairing request.
  pairing,

  /// The camera is there but refuses this phone; only pairing again helps.
  refused,
  connected,
}

/// A camera's shutter button, pressed from the phone.
abstract interface class ShutterRemote {
  /// What the camera calls itself, e.g. "EOS R".
  String get name;

  RemoteLink get link;

  Stream<RemoteLink> get links;

  /// Connects, and keeps connecting after a drop until [disconnect].
  Future<void> connect();

  Future<void> disconnect();

  /// Clicks the shutter button: takes a photo at the camera's shutter
  /// speed, or on BULB opens an exposure or closes the open one.
  Future<void> shoot();

  /// Opens a BULB exposure; the camera must be on BULB. Remotes that only
  /// click (Bluetooth) click, and the next click closes it.
  Future<void> openExposure();

  /// Closes the exposure [openExposure] opened.
  Future<void> closeExposure();

  /// Whether this link can take a photo at the camera's shutter speed.
  bool get canShoot;

  /// Whether this link can time a BULB exposure.
  bool get canBulb;

  /// Whether this link can start and stop a video recording.
  bool get canRecord;

  /// Clicks the movie button, which starts or stops a recording.
  Future<void> toggleRecording();

  /// Nudges a camera that may have gone to sleep, without shooting.
  Future<void> wake();
}

/// A camera found nearby or remembered from an earlier pairing.
class RemoteCamera extends Equatable {
  const RemoteCamera({required this.id, required this.name});

  /// The Bluetooth address on Android, a per-phone identifier on iPhone.
  final String id;
  final String name;

  Map<String, Object?> toJson() => {'id': id, 'name': name};

  static RemoteCamera? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'];
    final name = json['name'];
    if (id is! String || name is! String) return null;
    return RemoteCamera(id: id, name: name);
  }

  @override
  List<Object?> get props => [id, name];
}

const _maxNameLength = 32;
final _invisible = RegExp(
  '[\u0000-\u001F\u007F\u200E\u200F\u202A-\u202E\u2066-\u2069]',
);

/// A name a camera reports, without control or direction characters and cut
/// to a length the screen can show; [fallback] when nothing is left.
String cleanCameraName(String reported, {required String fallback}) {
  final clean = reported.replaceAll(_invisible, '').trim();
  if (clean.isEmpty) return fallback;
  return String.fromCharCodes(clean.runes.take(_maxNameLength));
}

class RemoteException implements Exception {
  const RemoteException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() => 'RemoteException($message, $cause)';
}

/// The click failed, and the camera may still hold the shutter button: an
/// exposure may be running until [ShutterRemote.closeExposure] succeeds.
class ButtonHeldException extends RemoteException {
  const ButtonHeldException(super.message, [super.cause]);
}
