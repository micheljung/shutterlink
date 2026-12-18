import 'dart:async';
import 'dart:typed_data';

import 'package:shutterlink/ptp/remote_control.dart';

/// A remote whose trigger answers what the test says.
class FakeRemoteControl implements RemoteControl {
  FakeRemoteControl({
    this.liveView,
    this.canTouchAf = false,
    this.zoomLevels = const [],
  });

  @override
  final LiveView? liveView;

  @override
  final bool canTouchAf;

  @override
  final List<int> zoomLevels;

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
  final _captureEnded = StreamController<void>.broadcast();
  final _settingChanges = StreamController<RemoteSettingState>.broadcast();

  /// The settings the camera reports, by setting.
  final states = <RemoteSetting, RemoteSettingState>{};

  /// Every [set], in order.
  final sets = <(RemoteSetting, int)>[];

  /// Thrown by the next [set], [focusAt], [zoom] or [close].
  Object? callFailure;

  /// Every [focusAt], in order.
  final focusPoints = <NormalizedPoint>[];

  /// Every [zoom], in order.
  final zooms = <(int, NormalizedPoint)>[];

  /// Every [open] and [close], in order.
  final calls = <String>[];

  void emitCaptureStarted() => _captureStarted.add(null);

  void emitCaptureEnded() => _captureEnded.add(null);

  /// Reports [state], as a change made on the body.
  void report(RemoteSettingState state) {
    states[state.setting] = state;
    _settingChanges.add(state);
  }

  @override
  bool get canTrigger => true;

  @override
  List<RemoteSetting> get settings =>
      RemoteSetting.values.where(states.containsKey).toList();

  @override
  RemoteSettingState? current(RemoteSetting setting) => states[setting];

  @override
  Stream<RemoteSettingState> get settingChanges => _settingChanges.stream;

  void _failIfAsked() {
    final error = callFailure;
    if (error != null) {
      callFailure = null;
      throw error;
    }
  }

  @override
  Future<void> set(RemoteSetting setting, int value) async {
    sets.add((setting, value));
    _failIfAsked();
  }

  @override
  Stream<void> get captureStarted => _captureStarted.stream;

  @override
  Stream<void> get captureEnded => _captureEnded.stream;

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
  Future<void> focusAt(NormalizedPoint point) async {
    focusPoints.add(point);
    _failIfAsked();
  }

  @override
  Future<void> zoom(int level, NormalizedPoint center) async {
    zooms.add((level, center));
    _failIfAsked();
  }

  @override
  Future<void> open() async => calls.add('open');

  @override
  Future<void> close() async {
    calls.add('close');
    _failIfAsked();
  }
}

/// Live view that sends the frames the test adds.
class FakeLiveView implements LiveView {
  final _frames = StreamController<Uint8List>.broadcast();
  final _holds = LiveViewHolds();

  /// Every [start] and [stop], in order.
  final calls = <String>[];

  /// Thrown by the next [start].
  Object? startFailure;

  /// Holds handed out so far, released or not.
  int holdsTaken = 0;

  /// Hold [start] and [stop], once called, until completed.
  Completer<void>? startGate;
  Completer<void>? stopGate;

  /// The last [start] that got through and no [stop] has ended since.
  bool isRunning = false;

  bool get isHeld => _holds.isHeld;

  /// Sends [frame], unless a hold pauses frames, as on a camera.
  void add(Uint8List frame) {
    if (!_holds.isHeld) _frames.add(frame);
  }

  /// Fails live view, which stops it.
  void addError(Object error) {
    isRunning = false;
    _frames.addError(error);
  }

  @override
  Stream<Uint8List> get frames => _frames.stream;

  /// Does nothing while running, as on Canon.
  @override
  Future<void> start() async {
    calls.add('start');
    if (isRunning) return;
    await startGate?.future;
    final error = startFailure;
    if (error != null) {
      startFailure = null;
      throw error;
    }
    isRunning = true;
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
    await stopGate?.future;
    isRunning = false;
  }

  @override
  double? fpsCap;

  @override
  LiveViewCounters counters = LiveViewCounters.zero;

  @override
  void resetCounters() => counters = LiveViewCounters.zero;

  @override
  void Function() hold() {
    holdsTaken++;
    return _holds.hold();
  }
}
