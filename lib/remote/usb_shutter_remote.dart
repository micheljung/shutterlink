import 'dart:async';

import '../ptp/camera_client.dart';
import '../ptp/shutter_control.dart';
import 'shutter_remote.dart';

/// Where [UsbShutterRemote] gets the camera on the cable: the app's one USB
/// connection, which Browse and Live Share use too.
abstract interface class UsbCameraSource {
  /// The connected USB camera, or null while there is none.
  CameraClient? get client;

  /// The cable's camera dropped and the connection is being re-established.
  bool get reconnecting;

  /// Fires whenever [client] or [reconnecting] may have changed.
  Stream<void> get changes;
}

/// Fires the shutter of the camera on the USB cable.
class UsbShutterRemote implements ShutterRemote {
  UsbShutterRemote(this._source);

  static const unnamedCamera = 'USB camera';

  /// [client]'s model, fit for the screen.
  static String nameOf(CameraClient? client) =>
      cleanCameraName(client?.deviceInfo.model ?? '', fallback: unnamedCamera);

  final UsbCameraSource _source;
  final _links = StreamController<RemoteLink>.broadcast(sync: true);
  StreamSubscription<void>? _changes;
  RemoteLink _link = RemoteLink.disconnected;

  ShutterControl? get _shutter => _source.client?.shutter;

  @override
  String get name => nameOf(_source.client);

  @override
  RemoteLink get link => _link;

  @override
  Stream<RemoteLink> get links => _links.stream;

  @override
  bool get canShoot => _shutter?.supportsPhoto ?? false;

  @override
  bool get canBulb => _shutter?.supportsBulb ?? false;

  @override
  bool get canRecord => false;

  RemoteLink _current() {
    if (_shutter != null) return RemoteLink.connected;
    return _source.reconnecting
        ? RemoteLink.connecting
        : RemoteLink.disconnected;
  }

  void _update() {
    final next = _changes == null ? RemoteLink.disconnected : _current();
    if (next == _link) return;
    _link = next;
    if (!_links.isClosed) _links.add(next);
  }

  @override
  Future<void> connect() async {
    _changes ??= _source.changes.listen((_) => _update());
    _update();
  }

  @override
  Future<void> disconnect() async {
    await _changes?.cancel();
    _changes = null;
    _update();
  }

  /// Disconnects for good and ends [links].
  Future<void> dispose() async {
    await disconnect();
    await _links.close();
  }

  ShutterControl _need() {
    final shutter = _shutter;
    if (shutter == null) {
      throw const RemoteException('The USB camera is not connected.');
    }
    return shutter;
  }

  Future<void> _run(
    Future<void> Function(ShutterControl shutter) action,
  ) async {
    final shutter = _need();
    try {
      await action(shutter);
    } on ShutterHeldException catch (error) {
      throw ButtonHeldException(
        'The camera may still hold the shutter button.',
        error,
      );
    } on PtpResponseException catch (error) {
      throw RemoteException('The camera refused the command.', error);
    } on CameraDisconnectedException catch (error) {
      throw RemoteException('The USB camera disconnected.', error);
    } on UnsupportedError catch (error) {
      // A run counts it as a missed shot instead of crashing.
      throw RemoteException(
        error.message ?? 'The camera cannot do this over USB.',
        error,
      );
    }
  }

  @override
  Future<void> shoot() => _run((shutter) => shutter.capture());

  @override
  Future<void> openExposure() => _run((shutter) {
    _requireBulb(shutter);
    return shutter.bulbStart();
  });

  @override
  Future<void> closeExposure() => _run((shutter) {
    _requireBulb(shutter);
    return shutter.bulbEnd();
  });

  static void _requireBulb(ShutterControl shutter) {
    if (!shutter.supportsBulb) {
      throw const RemoteException('This camera cannot do BULB over USB.');
    }
  }

  @override
  Future<void> toggleRecording() async =>
      throw const RemoteException('Video cannot be started over USB.');

  @override
  Future<void> wake() async {}
}
