import 'dart:async';
import 'dart:typed_data';

import 'package:shutterlink/ptp/remote_control.dart';

/// A remote whose trigger answers what the test says.
class FakeRemoteControl implements RemoteControl {
  FakeRemoteControl({this.liveView});

  @override
  final LiveView? liveView;

  /// What the next triggers answer, in order; [TriggerResult.fired] once
  /// it is empty.
  final results = <TriggerResult>[];

  /// Thrown by the next trigger instead of an answer.
  Object? failure;

  /// Holds [trigger] until completed.
  Completer<void>? triggerGate;

  /// Runs after a trigger that fires, as the camera writing the shot.
  void Function()? onFired;

  int triggers = 0;
  final _captureStarted = StreamController<void>.broadcast();

  void emitCaptureStarted() => _captureStarted.add(null);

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
      throw ArgumentError.value(setting);

  @override
  Stream<void> get captureStarted => _captureStarted.stream;

  @override
  Future<TriggerResult> trigger() async {
    triggers++;
    await triggerGate?.future;
    final error = failure;
    if (error != null) {
      failure = null;
      throw error;
    }
    final result = results.isEmpty ? TriggerResult.fired : results.removeAt(0);
    if (result == TriggerResult.fired) onFired?.call();
    return result;
  }

  @override
  Future<void> focusAt(NormalizedPoint point) async {}

  @override
  Future<void> zoom(int level, NormalizedPoint center) async {}

  @override
  Future<void> open() async {}

  @override
  Future<void> close() async {}
}

/// Live view that sends the frames the test adds.
class FakeLiveView implements LiveView {
  final _frames = StreamController<Uint8List>.broadcast();
  final _holds = LiveViewHolds();

  void add(Uint8List frame) => _frames.add(frame);

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  @override
  double? fpsCap;

  @override
  void Function() hold() => _holds.hold();
}
