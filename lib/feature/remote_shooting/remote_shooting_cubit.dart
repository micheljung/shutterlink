import 'dart:async';
import 'dart:typed_data';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../data/cr3_preview.dart';
import '../../data/settings_repository.dart';
import '../../ptp/remote_control.dart';
import '../../ptpip/camera_client.dart';
import '../capture/new_shot_detector.dart';
import '../gallery/photo_group.dart';

/// The chunk size of a Remote download, so frames interleave with it on
/// the camera's single queue. A starting value; the Phase 2 measurement of
/// fps against MB/s sets the final one.
const remoteDownloadChunkSize = 256 * 1024;

class RemoteShootingState extends Equatable {
  const RemoteShootingState({
    this.ready = false,
    this.triggering = false,
    this.latest,
    this.thumbnail,
    this.thumbnailFailed = false,
    this.downloadable = false,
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

  /// Every part of [latest] has arrived, or none came for a while.
  final bool downloadable;

  RemoteShootingState copyWith({
    bool? ready,
    bool? triggering,
    PhotoGroup? latest,
    Uint8List? Function()? thumbnail,
    bool? thumbnailFailed,
    bool? downloadable,
  }) => RemoteShootingState(
    ready: ready ?? this.ready,
    triggering: triggering ?? this.triggering,
    latest: latest ?? this.latest,
    thumbnail: thumbnail != null ? thumbnail() : this.thumbnail,
    thumbnailFailed: thumbnailFailed ?? this.thumbnailFailed,
    downloadable: downloadable ?? this.downloadable,
  );

  @override
  List<Object?> get props => [
    ready,
    triggering,
    latest,
    thumbnail,
    thumbnailFailed,
    downloadable,
  ];
}

/// Fires the shutter of [client]'s remote and follows the shots that land
/// on the card from then on. The shot after a release is found by a diff of
/// the newest folder, run at once after the release, on a capture the
/// camera reports, and as the detector does anyway.
class RemoteShootingCubit extends Cubit<RemoteShootingState> {
  RemoteShootingCubit(
    this._client, {
    this._settleDelay = defaultSettleDelay,
    this._detectorInterval = NewShotDetector.defaultInterval,
  }) : super(const RemoteShootingState());

  /// How long after a shot's last part Download waits for another, as for
  /// the RAW of a RAW+JPEG shot.
  static const defaultSettleDelay = Duration(seconds: 1);

  /// How long after a failed thumbnail it is tried once more.
  static const thumbnailRetryDelay = Duration(seconds: 1);

  /// How long after a failed baseline the next one is taken.
  static const baselineRetryDelay = Duration(seconds: 2);

  final CameraClient _client;
  final Duration _settleDelay;
  final Duration _detectorInterval;
  final _seen = <int>{};
  final _thumbnailTried = <int>{};
  final _thumbnailRetried = <int>{};
  final _cancelToken = CancelToken();
  NewShotDetector? _detector;
  StreamSubscription<int>? _handles;
  StreamSubscription<void>? _captures;
  Timer? _settle;
  Timer? _baselineRetry;
  Timer? _thumbnailRetry;
  bool _started = false;

  /// [close] has begun; [isClosed] turns true only once it is done.
  bool _closing = false;
  bool _loadingThumbnail = false;

  RemoteControl get _remote => _client.remoteControl!;

  /// Takes what is on the newest folder now as the baseline and starts
  /// watching for shots. A baseline that fails is taken again after
  /// [baselineRetryDelay]; on a camera that is gone, no shot is followed.
  Future<void> start() async {
    if (_started || _closing) return;
    _started = true;
    await _takeBaseline();
  }

  Future<void> _takeBaseline() async {
    final Set<int> baseline;
    try {
      baseline = {...await _client.newestFolderHandles()};
    } on CameraDisconnectedException {
      return;
    } on Exception {
      if (!_closing) {
        _baselineRetry = Timer(
          baselineRetryDelay,
          () => unawaited(_takeBaseline()),
        );
      }
      return;
    }
    if (_closing) return;
    final detector = _detector = NewShotDetector(
      client: _client,
      baseline: baseline,
      isResolved: _seen.contains,
      consumerBusy: () => false,
      interval: _detectorInterval,
    );
    _handles = detector.handles.listen(_resolve);
    _captures = _remote.captureStarted.listen((_) => detector.requestDiff());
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
      return result;
    } finally {
      _emit(state.copyWith(triggering: false));
    }
  }

  Future<void> _resolve(int handle) async {
    if (!_seen.add(handle)) return;
    final CameraObject? object;
    try {
      object = await _client.objectInfo(handle);
    } on Exception {
      // The next diff offers it again.
      _seen.remove(handle);
      return;
    }
    if (object == null || isClosed) return;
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
      RemoteShootingState(
        ready: state.ready,
        triggering: state.triggering,
        latest: group,
        thumbnail: sameShot ? state.thumbnail : null,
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
    while (!_loadingThumbnail && !_closing && state.thumbnail == null) {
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
      try {
        bytes = switch (source.kind) {
          CameraObjectKind.jpeg => await _client.thumbnail(
            source.handle,
            cancelToken: _cancelToken,
            urgent: true,
          ),
          CameraObjectKind.raw => await readCr3Preview(
            _client,
            source,
            cancelToken: _cancelToken,
            step: remoteDownloadChunkSize,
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
        _emit(state.copyWith(thumbnail: () => bytes, thumbnailFailed: false));
      }
    }
  }

  void _emit(RemoteShootingState next) {
    if (!isClosed) emit(next);
  }

  @override
  Future<void> close() async {
    _closing = true;
    _cancelToken.cancel();
    _settle?.cancel();
    _baselineRetry?.cancel();
    _thumbnailRetry?.cancel();
    // Stops the detector's timer before the first await.
    final detector = _detector?.close();
    await _handles?.cancel();
    await _captures?.cancel();
    await detector;
    return super.close();
  }
}
