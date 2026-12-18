import 'dart:async';

import '../ptp/remote_control.dart';
import 'demo_camera_client.dart';
import 'phone_camera.dart';

/// The demo camera's remote: the shutter only, through the phone's camera.
/// It has no live view and no settings.
class DemoRemoteControl implements RemoteControl {
  DemoRemoteControl(this._client, this._camera);

  final DemoCameraClient _client;
  final PhoneCamera _camera;

  /// The phone's camera is open; a second one would fail.
  bool _taking = false;

  @override
  LiveView? get liveView => null;

  @override
  bool get canTouchAf => false;

  @override
  List<int> get zoomLevels => const [];

  @override
  bool get canTrigger => true;

  @override
  List<RemoteSetting> get settings => const [];

  @override
  RemoteSettingState? current(RemoteSetting setting) => null;

  @override
  Stream<RemoteSettingState> get settingChanges => const Stream.empty();

  @override
  Future<void> set(RemoteSetting setting, int value) async =>
      throw ArgumentError.value(setting, 'setting', 'The demo has no settings');

  @override
  Stream<void> get captureStarted => const Stream.empty();

  @override
  Stream<void> get captureEnded => const Stream.empty();

  /// Opens the phone's camera and puts the photo on the card as a new shot.
  /// Backing out of the camera takes nothing, which reads as
  /// [TriggerResult.cancelled]. The system camera sends the app to the
  /// background, so [close] and [open] may run meanwhile; the shot is still
  /// added. A failing camera or file throws, as from
  /// [PhoneCamera.takePhoto] and [DemoCameraClient.addShot].
  @override
  Future<TriggerResult> trigger() async {
    if (_taking) return TriggerResult.busy;
    _taking = true;
    try {
      final shot = await _camera.takePhoto();
      if (shot == null) return TriggerResult.cancelled;
      await _client.addShot(shot);
      return TriggerResult.fired;
    } finally {
      _taking = false;
    }
  }

  @override
  Future<void> focusAt(NormalizedPoint point) async =>
      throw UnsupportedError('The demo camera has no touch AF');

  @override
  Future<void> zoom(int level, NormalizedPoint center) async =>
      throw UnsupportedError('The demo camera has no zoom');

  /// Nothing to switch on.
  @override
  Future<void> open() async {}

  /// Nothing to undo, and a trigger in flight is left to finish.
  @override
  Future<void> close() async {}
}
