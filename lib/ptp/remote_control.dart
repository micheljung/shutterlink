import 'dart:async';
import 'dart:typed_data';

import 'package:equatable/equatable.dart';

/// A point on the live-view image, 0..1 from the top-left corner.
class NormalizedPoint extends Equatable {
  const NormalizedPoint(this.x, this.y)
    : assert(x >= 0 && x <= 1, 'x must be within 0..1'),
      assert(y >= 0 && y <= 1, 'y must be within 0..1');

  static const center = NormalizedPoint(0.5, 0.5);

  final double x;
  final double y;

  @override
  List<Object?> get props => [x, y];
}

/// An area of the live-view image, in [NormalizedPoint] coordinates.
class NormalizedRect extends Equatable {
  const NormalizedRect(this.left, this.top, this.width, this.height)
    : assert(left >= 0 && width >= 0 && left + width <= 1, 'x out of 0..1'),
      assert(top >= 0 && height >= 0 && top + height <= 1, 'y out of 0..1');

  final double left;
  final double top;
  final double width;
  final double height;

  @override
  List<Object?> get props => [left, top, width, height];
}

/// The core exposure and focus settings a remote offers.
enum RemoteSetting {
  shutterSpeed,
  aperture,
  iso,
  exposureCompensation,
  whiteBalance,
  driveMode,
  afMode,
}

/// A camera value with its display label.
class RemoteSettingValue extends Equatable {
  const RemoteSettingValue(this.raw, this.label);

  /// The value as the camera encodes it; [RemoteControl.set] takes it back.
  final int raw;
  final String label;

  @override
  List<Object?> get props => [raw, label];
}

class RemoteSettingState extends Equatable {
  const RemoteSettingState({
    required this.setting,
    required this.value,
    required this.allowed,
    required this.locked,
  });

  final RemoteSetting setting;
  final RemoteSettingValue value;

  /// The values the camera accepts now, in its order.
  final List<RemoteSettingValue> allowed;

  /// The camera's mode or the property itself does not let it be changed.
  final bool locked;

  @override
  List<Object?> get props => [setting, value, allowed, locked];
}

enum TriggerResult {
  /// The camera took a shot.
  fired,

  /// The camera accepted the release but took nothing, as when autofocus
  /// found no target.
  afFailed,

  /// The camera was still busy, e.g. saving the last shot.
  busy,

  /// The person backed out before a shot was taken, as from the demo's
  /// phone camera. Nothing went wrong.
  cancelled,
}

/// Remote shooting on one connected camera. Valid for the session it came
/// from; every member may throw once the camera is gone.
abstract interface class RemoteControl {
  /// Null when the camera streams no live view.
  LiveView? get liveView;

  /// Whether [focusAt] works.
  bool get canTouchAf;

  /// Magnifications [zoom] takes, 1 (no zoom) first; empty without zoom.
  List<int> get zoomLevels;

  /// Whether [trigger] works.
  bool get canTrigger;

  /// The settings this camera reports, in [RemoteSetting] order.
  List<RemoteSetting> get settings;

  /// Null for a setting not in [settings].
  RemoteSettingState? current(RemoteSetting setting);

  /// A setting's new state, whether it changed here or on the body.
  Stream<RemoteSettingState> get settingChanges;

  /// Sends [value], one of the state's allowed raw values. The change shows
  /// on [settingChanges] once the camera reports it. Throws a [StateError]
  /// for a locked setting and an [ArgumentError] for a value not allowed.
  Future<void> set(RemoteSetting setting, int value);

  /// A capture began on the camera, whoever released the shutter. Empty for
  /// cameras that do not report it.
  Stream<void> get captureStarted;

  /// A capture that [captureStarted] reported is over and the camera is
  /// idle again; by then the shot is expected to be on the card, but a
  /// periodic diff is the backstop. Empty for cameras that do not report
  /// it.
  Stream<void> get captureEnded;

  /// Takes a single shot, whatever the drive mode.
  Future<TriggerResult> trigger();

  /// Focuses on [point] of the live-view image.
  Future<void> focusAt(NormalizedPoint point);

  /// Magnifies live view around [center]; [level] is one of [zoomLevels].
  Future<void> zoom(int level, NormalizedPoint center);

  /// Switches the camera to remote use, e.g. faster setting updates.
  /// Idempotent.
  Future<void> open();

  /// Stops live view and undoes [open]. Idempotent.
  Future<void> close();
}

/// What a live view counted since it was made or its counters were last
/// reset, for measuring it. A camera that cannot tell reports zeros.
class LiveViewCounters extends Equatable {
  const LiveViewCounters({
    this.notReady = 0,
    this.busy = 0,
    this.errors = 0,
    this.watchdogAborts = 0,
  });

  static const zero = LiveViewCounters();

  /// Frame requests the camera answered without a new frame, as Canon's
  /// 0xA102.
  final int notReady;

  /// Frame requests the camera answered busy.
  final int busy;

  /// Failures that stopped live view, a refused start included.
  final int errors;

  /// Of [errors], the transactions the session watchdog cut off.
  final int watchdogAborts;

  LiveViewCounters operator +(LiveViewCounters other) => LiveViewCounters(
    notReady: notReady + other.notReady,
    busy: busy + other.busy,
    errors: errors + other.errors,
    watchdogAborts: watchdogAborts + other.watchdogAborts,
  );

  LiveViewCounters operator -(LiveViewCounters other) => LiveViewCounters(
    notReady: notReady - other.notReady,
    busy: busy - other.busy,
    errors: errors - other.errors,
    watchdogAborts: watchdogAborts - other.watchdogAborts,
  );

  @override
  List<Object?> get props => [notReady, busy, errors, watchdogAborts];
}

/// The camera's live view.
abstract interface class LiveView {
  /// JPEG frames, across [start] and [stop]. A failure arrives as an error,
  /// after which live view is stopped.
  Stream<Uint8List> get frames;

  /// Idempotent. Throws when the camera refuses live view.
  Future<void> start();

  /// Hands the view back to the camera. Idempotent.
  Future<void> stop();

  /// The most frames per second to fetch; null fetches as fast as the link
  /// allows.
  double? get fpsCap;
  set fpsCap(double? value);

  /// Pauses frames until the returned release is called. Holds nest: frames
  /// run only while none is outstanding. Releasing twice does nothing.
  void Function() hold();

  /// Counted across every [start] since the last [resetCounters].
  LiveViewCounters get counters;

  /// Counts from zero again.
  void resetCounters();
}

/// Reference-counted pauses, as [LiveView.hold] hands them out.
class LiveViewHolds {
  int _holds = 0;
  Completer<void>? _released;

  bool get isHeld => _holds > 0;

  /// Completes once no hold is outstanding.
  Future<void> get released =>
      _holds == 0 ? Future.value() : (_released ??= Completer<void>()).future;

  void Function() hold() {
    _holds++;
    var done = false;
    return () {
      if (done) {
        return;
      }
      done = true;
      _holds--;
      if (_holds == 0) {
        _released?.complete();
        _released = null;
      }
    };
  }
}
