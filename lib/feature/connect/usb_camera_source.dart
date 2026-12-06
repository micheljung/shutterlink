import 'dart:async';

import '../../ptp/camera_client.dart';
import '../../remote/usb_shutter_remote.dart';
import 'connect_cubit.dart';
import 'connect_state.dart';

/// Hands the intervalometer the app's camera connection while that runs
/// over the USB cable, and no camera while it runs over Wi-Fi or is down.
class ConnectUsbCameraSource implements UsbCameraSource {
  ConnectUsbCameraSource(this._connect);

  final ConnectCubit _connect;

  @override
  CameraClient? get client => switch (_connect.state) {
    ConnectConnected(:final client, target: UsbTarget()) => client,
    _ => null,
  };

  @override
  bool get reconnecting => switch (_connect.state) {
    ConnectReconnecting(:final usb) => usb,
    _ => false,
  };

  @override
  Stream<void> get changes => _connect.stream;
}
