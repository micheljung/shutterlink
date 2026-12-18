import 'dart:async';
import 'dart:collection';
import 'dart:math';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../data/cr3_preview.dart';
import '../../data/exif.dart';
import '../../data/settings_repository.dart';
import '../../ptp/remote_control.dart';
import '../../ptpip/camera_client.dart';
import '../capture/new_shot_detector.dart';
import '../gallery/photo_group.dart';
import '../gallery/thumbnail_cache.dart';

/// The chunk size of a Remote download, so frames interleave with it on
/// the camera's single queue. A starting value; the Phase 2 measurement of
/// fps against MB/s sets the final one.
const remoteDownloadChunkSize = 256 * 1024;

enum LiveViewStatus {
  /// Not started, paused, or the camera has none.
  off,

  /// Started; frames come while no hold pauses them.
  running,

  /// Live view stopped on an error or would not start.
  failed,
}

class RemoteShootingState extends Equatable {
  const RemoteShootingState({
    this.ready = false,
    this.triggering = false,
    this.latest,
    this.thumbnail,
    this.thumbnailFailed = false,
    this.thumbnailTurns = 0,
    this.downloadable = false,
    this.liveView = LiveViewStatus.off,
    this.settings = const [],
    this.lastTrigger,
    this.afPoint,
    this.afFailed = false,
    this.zoomLevel = 1,
  });

  /// The baseline is taken, so a shot from now on is followed. Before it,
  /// a shot could land in the baseline and never show.
  final bool ready;

  /// A trigger is running.
  final bool triggering;

  /// The newest shot since Remote opened, JPEG and RAW together.
  final PhotoGroup? latest;

  /// [latest]'s thumbnail, once fetched.
  final Uint8List? thumbnail;

  /// No thumbnail could be loaded for [latest], and none is being tried.
  final bool thumbnailFailed;

  /// Clockwise quarter turns that show [thumbnail] upright.
  final int thumbnailTurns;

  /// Every part of [latest] has arrived, or none came for a while.
  final bool downloadable;

  final LiveViewStatus liveView;

  /// The settings the camera reports, in [RemoteSetting] order.
  final List<RemoteSettingState> settings;

  /// What the last trigger answered.
  final TriggerResult? lastTrigger;

  /// Where focus was last asked for, since live view last started.
  final NormalizedPoint? afPoint;

  /// The last focus or release found nothing to focus on.
  final bool afFailed;

  /// The camera's live-view magnification, 1 without zoom. A live view
  /// that stops and starts again is taken to be unmagnified.
  final int zoomLevel;

  RemoteShootingState copyWith({
    bool? ready,
    bool? triggering,
    PhotoGroup? latest,
    Uint8List? Function()? thumbnail,
    bool? thumbnailFailed,
    int? thumbnailTurns,
    bool? downloadable,
    LiveViewStatus? liveView,
    List<RemoteSettingState>? settings,
    TriggerResult? lastTrigger,
    NormalizedPoint? Function()? afPoint,
    bool? afFailed,
    int? zoomLevel,
  }) => RemoteShootingState(
    ready: ready ?? this.ready,
    triggering: triggering ?? this.triggering,
    latest: latest ?? this.latest,
    thumbnail: thumbnail != null ? thumbnail() : this.thumbnail,
    thumbnailFailed: thumbnailFailed ?? this.thumbnailFailed,
    thumbnailTurns: thumbnailTurns ?? this.thumbnailTurns,
    downloadable: downloadable ?? this.downloadable,
    liveView: liveView ?? this.liveView,
    settings: settings ?? this.settings,
    lastTrigger: lastTrigger ?? this.lastTrigger,
    afPoint: afPoint != null ? afPoint() : this.afPoint,
    afFailed: afFailed ?? this.afFailed,
    zoomLevel: zoomLevel ?? this.zoomLevel,
  );

  @override
  List<Object?> get props => [
    ready,
    triggering,
    latest,
    thumbnail,
    thumbnailFailed,
    thumbnailTurns,
    downloadable,
    liveView,
    settings,
    lastTrigger,
    afPoint,
    afFailed,
    zoomLevel,
  ];
}

/// Remote shooting on [client]: live view, settings, touch AF and zoom,
/// the shutter, and the shots that land on the card from then on.
///
/// [start] switches the camera to remote use and starts live view; [pause]
/// and [resume] follow the app to the background and back; [close] hands
/// the camera back. They run one after the other, and of those still
/// waiting only the last runs, so a quick background and foreground ends
/// with the camera taken. Once [detach]ed, or once the client is gone, nothing
/// more is asked of the camera.
///
/// The shot after a release is found by a diff of the newest folder, run at
/// once after the release, as a capture starts and ends on the camera, and
/// as the detector does anyway. The cubit takes no live-view hold of its
/// own (owner decision 5): frames resume as soon as the remote's capture
/// hold is released, and the thumbnail is fetched urgently alongside them.
class RemoteShootingCubit extends Cubit<RemoteShootingState> {
  RemoteShootingCubit(
    this._client, {
    this._settleDelay = defaultSettleDelay,
    this._detectorInterval = NewShotDetector.defaultInterval,
    this._thumbnailCache,
  }) : super(const RemoteShootingState());

  /// How long after a shot's last part Download waits for another, as for
  /// the RAW of a RAW+JPEG shot.
  static const defaultSettleDelay = Duration(seconds: 1);

  /// How long after a failed thumbnail it is tried once more.
  static const thumbnailRetryDelay = Duration(seconds: 1);

  /// How long after a failed baseline the next one is taken.
  static const baselineRetryDelay = Duration(seconds: 2);

  /// The window of [averageFps].
  static const fpsWindow = Duration(seconds: 30);

  final CameraClient _client;
  final Duration _settleDelay;
  final Duration _detectorInterval;

  /// Where the turns of a photo are looked up and kept, as for the grid.
  final ThumbnailCache? _thumbnailCache;
  final _seen = <int>{};
  final _thumbnailTried = <int>{};
  final _thumbnailRetried = <int>{};
  final _cancelToken = CancelToken();
  final _frames = StreamController<Uint8List>.broadcast();
  final _frameTimes = Queue<DateTime>();
  DateTime _fpsSince = clock.now();
  NewShotDetector? _detector;
  StreamSubscription<int>? _handles;
  StreamSubscription<void>? _captures;
  StreamSubscription<void>? _captureEnds;
  StreamSubscription<Uint8List>? _liveFrames;
  StreamSubscription<RemoteSettingState>? _settingChanges;
  Timer? _settle;
  Timer? _baselineRetry;
  Timer? _thumbnailRetry;
  bool _started = false;

  /// Live view was started and has not stopped since: not handed back, and
  /// no failure stopped it.
  bool _liveViewOn = false;

  /// The last open, hand-back or close, run one after the other so a stop
  /// still running never overtakes the start after it.
  Future<void> _lifecycle = Future.value();

  /// Bumped by [start], [pause], [resume] and [close]; a queued request
  /// that is no longer the latest is skipped, so the last one wins, and
  /// [close] always does.
  int _lifecycleRequest = 0;

  /// [close] has begun; [isClosed] turns true only once it is done.
  bool _closing = false;

  /// The client is gone or no longer the mode's; it is not called again.
  bool _detached = false;
  bool _loadingThumbnail = false;

  RemoteControl get _remote => _client.remoteControl!;

  /// Live-view JPEG frames, as the camera sends them.
  Stream<Uint8List> get frames => _frames.stream;

  /// Frames per second over the last [fpsWindow], or since live view last
  /// started if that is shorter.
  double get averageFps {
    final now = clock.now();
    _pruneFrames(now);
    final since = now.subtract(fpsWindow);
    final elapsed = now.difference(
      _fpsSince.isAfter(since) ? _fpsSince : since,
    );
    return elapsed <= Duration.zero
        ? 0
        : _frameTimes.length *
              Duration.microsecondsPerSecond /
              elapsed.inMicroseconds;
  }

  /// Opens the remote, starts live view, and takes what is on the newest
  /// folder now as the baseline for the shots to follow. A baseline that
  /// fails is taken again after [baselineRetryDelay]; on a camera that is
  /// gone, no shot is followed.
  Future<void> start() async {
    if (_started || _closing || _detached) return;
    _started = true;
    unawaited(_client.disconnected.then((_) => detach()));
    _settingChanges = _remote.settingChanges.listen((_) => _emitSettings());
    _emitSettings();
    _liveFrames = _remote.liveView?.frames.listen(
      _onFrame,
      onError: (Object _) {
        _liveViewOn = false;
        if (!_detached && !_closing) {
          _emit(state.copyWith(liveView: LiveViewStatus.failed));
        }
      },
    );
    await Future.wait([_request(open: true), _takeBaseline()]);
  }

  /// Queues opening the remote ([open]) or handing it back. Runs once the
  /// requests before it are done, and only if no later one came meanwhile.
  Future<void> _request({required bool open}) {
    final request = ++_lifecycleRequest;
    return _queue(() async {
      if (request != _lifecycleRequest) return;
      if (open) {
        await _open();
      } else {
        await _handBack();
      }
    });
  }

  Future<void> _queue(Future<void> Function() step) {
    final run = _lifecycle.then((_) => step());
    _lifecycle = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  /// Opens the remote and starts its live view.
  Future<void> _open() async {
    if (_detached || _closing) return;
    try {
      await _remote.open();
      final liveView = _remote.liveView;
      if (liveView == null || _detached || _closing) return;
      // A start while live view runs does nothing on the camera, which
      // keeps its magnification; only one from stopped starts over.
      if (_liveViewOn) {
        _emit(state.copyWith(liveView: LiveViewStatus.running));
      } else {
        resetFps();
        _emit(_unzoomed(state).copyWith(liveView: LiveViewStatus.running));
      }
      _liveViewOn = true;
      await liveView.start();
    } on CameraDisconnectedException {
      _liveViewOn = false;
      return;
    } on Exception {
      _liveViewOn = false;
      if (!_detached && !_closing) {
        _emit(state.copyWith(liveView: LiveViewStatus.failed));
      }
    }
  }

  /// Stops live view and hands the camera back, as when the app goes to
  /// the background.
  Future<void> pause() async {
    if (!_started || _detached || _closing) return;
    await _request(open: false);
  }

  /// Opens the remote and starts live view again, after [pause] or a live
  /// view that failed.
  Future<void> resume() async {
    if (!_started || _detached || _closing) return;
    await _request(open: true);
  }

  /// [state] without zoom or AF point, as a live view that starts over has
  /// neither.
  static RemoteShootingState _unzoomed(RemoteShootingState state) =>
      state.copyWith(zoomLevel: 1, afPoint: () => null, afFailed: false);

  /// Stops live view, then closes the remote. Best effort: the camera may
  /// be gone by now.
  Future<void> _handBack() async {
    if (_detached) return;
    _liveViewOn = false;
    _emit(_unzoomed(state).copyWith(liveView: LiveViewStatus.off));
    try {
      await _remote.liveView?.stop();
      if (_detached) return;
      await _remote.close();
    } on Exception {
      // Gone or refusing; nothing more to hand back.
    }
  }

  /// The client is no longer the mode's, as while it reconnects: from now
  /// on nothing is asked of it.
  void detach() {
    if (_detached) return;
    _detached = true;
    _settle?.cancel();
    _baselineRetry?.cancel();
    _thumbnailRetry?.cancel();
    _emit(state.copyWith(liveView: LiveViewStatus.off));
    unawaited(_detector?.close());
  }

  void _onFrame(Uint8List frame) {
    if (_frames.isClosed) return;
    final now = clock.now();
    _frameTimes.add(now);
    _pruneFrames(now);
    _frames.add(frame);
  }

  /// Starts [averageFps] over from now, as when live view starts.
  void resetFps() {
    _frameTimes.clear();
    _fpsSince = clock.now();
  }

  void _pruneFrames(DateTime now) {
    final start = now.subtract(fpsWindow);
    while (_frameTimes.isNotEmpty && !_frameTimes.first.isAfter(start)) {
      _frameTimes.removeFirst();
    }
  }

  void _emitSettings() => _emit(
    state.copyWith(
      settings: [
        for (final setting in _remote.settings) ?_remote.current(setting),
      ],
    ),
  );

  /// Sends [value] for [setting]; the change shows once the camera reports
  /// it. Throws what the remote throws.
  Future<void> set(RemoteSetting setting, int value) =>
      _remote.set(setting, value);

  Future<void> _takeBaseline() async {
    if (_closing || _detached) return;
    final Set<int> baseline;
    try {
      baseline = {...await _client.newestFolderHandles()};
    } on CameraDisconnectedException {
      return;
    } on Exception {
      if (!_closing && !_detached) {
        _baselineRetry = Timer(
          baselineRetryDelay,
          () => unawaited(_takeBaseline()),
        );
      }
      return;
    }
    if (_closing || _detached) return;
    final detector = _detector = NewShotDetector(
      client: _client,
      baseline: baseline,
      isResolved: _seen.contains,
      consumerBusy: () => false,
      interval: _detectorInterval,
    );
    _handles = detector.handles.listen(_resolve);
    _captures = _remote.captureStarted.listen((_) => detector.requestDiff());
    // 0xC185 comes as the capture starts, before the file is on the card;
    // by the end of the capture it is expected to be there. The periodic
    // diff is the backstop.
    _captureEnds = _remote.captureEnded.listen((_) => detector.requestDiff());
    detector.start();
    _emit(state.copyWith(ready: true));
  }

  /// Fires the shutter once and looks for the shot right away. Throws what
  /// the remote throws.
  Future<TriggerResult> trigger() async {
    _emit(state.copyWith(triggering: true));
    try {
      final result = await _remote.trigger();
      if (result == TriggerResult.fired) _detector?.requestDiff();
      _emit(
        state.copyWith(
          lastTrigger: result,
          afFailed: result == TriggerResult.afFailed,
        ),
      );
      return result;
    } finally {
      _emit(state.copyWith(triggering: false));
    }
  }

  /// Focuses on [point]; a failure shows as [RemoteShootingState.afFailed].
  Future<void> focusAt(NormalizedPoint point) async {
    _emit(state.copyWith(afPoint: () => point, afFailed: false));
    try {
      await _remote.focusAt(point);
    } on CameraDisconnectedException {
      return;
    } on Exception {
      if (state.afPoint == point) _emit(state.copyWith(afFailed: true));
    }
  }

  /// Magnifies live view to [level] around [center]. A level the camera
  /// refuses leaves the magnification as it was.
  Future<void> zoom(int level, NormalizedPoint center) async {
    try {
      await _remote.zoom(level, center);
    } on Exception {
      return;
    }
    _emit(state.copyWith(zoomLevel: level));
  }

  Future<void> _resolve(int handle) async {
    if (_detached || !_seen.add(handle)) return;
    final CameraObject? object;
    try {
      object = await _client.objectInfo(handle);
    } on Exception {
      // The next diff offers it again.
      _seen.remove(handle);
      return;
    }
    if (object == null || isClosed || _detached) return;
    final current = state.latest;
    // Newest first, so an older shot resolved late is not the first.
    final groups = groupPhotos([
      ...?current?.filesFor(DownloadFormat.both),
      object,
    ]);
    final group = groups.firstWhere(
      (group) => group.filesFor(DownloadFormat.both).contains(object),
    );
    final sameShot =
        current != null &&
        current
            .filesFor(DownloadFormat.both)
            .any(group.filesFor(DownloadFormat.both).contains);
    if (current != null && !sameShot && groups.first != group) return;
    final complete = group.jpeg != null && group.raw != null;
    _settle?.cancel();
    if (!complete) {
      _settle = Timer(_settleDelay, () {
        if (state.latest == group) _emit(state.copyWith(downloadable: true));
      });
    }
    _emit(
      state.copyWith(
        latest: group,
        thumbnail: () => sameShot ? state.thumbnail : null,
        thumbnailFailed: false,
        thumbnailTurns: sameShot ? state.thumbnailTurns : 0,
        downloadable: complete,
      ),
    );
    await _loadThumbnail();
  }

  /// The latest shot's thumbnail: the JPEG's when the JPEG is known,
  /// otherwise the CR3's embedded preview. One load runs at a time; once it
  /// is done without a thumbnail, the shot as it is then gets the next try.
  /// A part whose load threw is tried once more after
  /// [thumbnailRetryDelay]; after that, or once it has none, it is not
  /// asked again and the shot shows its thumbnail as failed.
  Future<void> _loadThumbnail() async {
    while (!_loadingThumbnail &&
        !_closing &&
        !_detached &&
        state.thumbnail == null) {
      final source = state.latest?.thumbnailSource;
      if (source == null) return;
      if (!_thumbnailTried.add(source.handle)) {
        if (!(_thumbnailRetry?.isActive ?? false)) {
          _emit(state.copyWith(thumbnailFailed: true));
        }
        return;
      }
      _loadingThumbnail = true;
      Uint8List? bytes;
      final head = BytesBuilder(copy: false);
      try {
        bytes = switch (source.kind) {
          // Urgent, so it can't be cancelled; it is short.
          CameraObjectKind.jpeg => await _client.thumbnail(
            source.handle,
            urgent: true,
          ),
          CameraObjectKind.raw => await readCr3Preview(
            _client,
            source,
            cancelToken: _cancelToken,
            step: remoteDownloadChunkSize,
            into: head,
          ),
        };
      } on TransferCancelledException {
        // Closed while it loaded.
        return;
      } on Exception {
        bytes = null;
        if (_thumbnailRetried.add(source.handle)) {
          _thumbnailRetry?.cancel();
          _thumbnailRetry = Timer(thumbnailRetryDelay, () {
            _thumbnailTried.remove(source.handle);
            unawaited(_loadThumbnail());
          });
        }
      } finally {
        _loadingThumbnail = false;
      }
      final latest = state.latest;
      if (bytes != null &&
          latest != null &&
          latest.filesFor(DownloadFormat.both).contains(source)) {
        _emit(
          state.copyWith(
            thumbnail: () => bytes,
            thumbnailFailed: false,
            thumbnailTurns: 0,
          ),
        );
        if (!_client.thumbnailsUpright) {
          unawaited(_turnUpright(source, bytes, head.takeBytes()));
        }
      }
    }
  }

  /// Turns [thumbnail] of [source] upright, as the grid does: by the turns
  /// a preview stored for the photo, else by the photo's own orientation,
  /// read from [head] (a CR3's start, read for its preview) or from the
  /// head of the JPEG. What is read is kept for the grid.
  Future<void> _turnUpright(
    CameraObject source,
    Uint8List thumbnail,
    Uint8List head,
  ) async {
    if (_detached) return;
    try {
      var turns = await _thumbnailCache?.loadTurns(source);
      if (turns == null) {
        if (_detached) return;
        final orientation = switch (source.kind) {
          CameraObjectKind.raw => cr3Orientation(head),
          CameraObjectKind.jpeg => exifOrientation(await _readHead(source)),
        };
        if (orientation == null) return;
        turns = quarterTurnsOf(orientation);
        unawaited(_thumbnailCache?.rememberTurns(source, turns));
      }
      if (identical(state.thumbnail, thumbnail)) {
        _emit(
          state.copyWith(thumbnailTurns: extraQuarterTurns(turns, thumbnail)),
        );
      }
    } on Exception {
      // Shown as the camera stored it.
    } on RangeError {
      // Malformed metadata; shown as the camera stored it.
    }
  }

  Future<Uint8List> _readHead(CameraObject jpeg) async {
    final head = BytesBuilder(copy: false);
    await _client.download(
      jpeg,
      (chunk) async => head.add(chunk),
      length: min(exifReadCap, jpeg.size),
      cancelToken: _cancelToken,
    );
    return head.takeBytes();
  }

  void _emit(RemoteShootingState next) {
    if (!isClosed) emit(next);
  }

  /// Hands the camera back unless the client is gone, then stops following
  /// shots.
  @override
  Future<void> close() async {
    if (_closing) return;
    final handBack = _started && !_detached;
    _closing = true;
    _cancelToken.cancel();
    _settle?.cancel();
    _baselineRetry?.cancel();
    _thumbnailRetry?.cancel();
    // Stops the detector's timer before the first await.
    final detector = _detector?.close();
    // After whatever runs now, and ahead of every request still queued.
    _lifecycleRequest++;
    if (handBack) await _queue(_handBack);
    await _liveFrames?.cancel();
    await _settingChanges?.cancel();
    await _handles?.cancel();
    await _captures?.cancel();
    await _captureEnds?.cancel();
    await detector;
    await _frames.close();
    return super.close();
  }
}
