import 'dart:async';

import 'package:shutterlink/ptp/shutter_control.dart';
import 'package:shutterlink/ptpip/camera_client.dart';
import 'package:shutterlink/remote/usb_shutter_remote.dart';

import 'fake_camera_client.dart';

/// Records the calls of a camera's shutter; [error] makes them throw.
class FakeShutterControl implements ShutterControl {
  FakeShutterControl({this.supportsBulb = false, this.supportsPhoto = true});

  final calls = <String>[];

  /// Thrown by every call while set; an [Exception] or an [Error].
  Object? error;

  @override
  final bool supportsBulb;

  @override
  final bool supportsPhoto;

  Future<void> _call(String call) async {
    calls.add(call);
    final error = this.error;
    if (error != null) throw error;
  }

  @override
  Future<void> capture() => _call('capture');

  @override
  Future<void> bulbStart() => _call('bulbStart');

  @override
  Future<void> bulbEnd() => _call('bulbEnd');
}

/// The USB camera of a test; the test sets it and calls [notify].
class FakeUsbCameraSource implements UsbCameraSource {
  FakeUsbCameraSource([this.client]);

  @override
  CameraClient? client;

  @override
  bool reconnecting = false;

  final _changes = StreamController<void>.broadcast(sync: true);

  @override
  Stream<void> get changes => _changes.stream;

  void notify() => _changes.add(null);

  /// A camera with [shutter] is plugged in.
  void plugIn(ShutterControl? shutter, {String model = 'Canon EOS R'}) {
    client = FakeCameraClient(const [])
      ..shutter = shutter
      ..model = model;
    reconnecting = false;
    notify();
  }

  void unplug({bool reconnecting = false}) {
    client = null;
    this.reconnecting = reconnecting;
    notify();
  }
}
