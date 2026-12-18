import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../data/download_history.dart';
import '../../data/settings_repository.dart';
import '../../ptp/remote_control.dart';
import '../../ptpip/camera_client.dart';
import '../download/download_cubit.dart';
import '../download/download_state.dart';
import '../gallery/thumbnail_cache.dart';
import '../history/download_history_cubit.dart';
import '../mode/attached_client.dart';
import '../mode/mode_back_button.dart';
import '../mode/operating_mode.dart';
import '../settings/settings_cubit.dart';
import '../spacing.dart';
import '../upload/upload_status_indicator.dart';
import 'live_view_debug_overlay.dart';
import 'live_view_geometry.dart';
import 'remote_shooting_cubit.dart';

/// Remote: live view with pinch zoom and touch AF, the core settings, the
/// shutter, and the latest shot for download.
///
/// The camera is taken for remote use while the screen shows and handed
/// back when it goes or the app goes to the background. While the camera
/// reconnects, the dead client is not called; the next one gets a new
/// screen.
class RemoteShootingScreen extends StatelessWidget {
  const RemoteShootingScreen({super.key, required this.client});

  /// A client with a remote control.
  final CameraClient client;

  /// Whether the live-view numbers show. Never in a release build;
  /// profile builds keep them, since they measure. Screenshots can turn it
  /// off to show the app as released.
  @visibleForTesting
  static bool showsDebugOverlay = !kReleaseMode;

  static const shutterLabel = 'Shoot';
  static const downloadLabel = 'Download';
  static const resumeLabel = 'Resume';
  static const retryLabel = 'Restart live view';
  static const noShotText = 'Shots you take appear here.';
  static const latestShotLabel = 'Latest shot';
  static const savedText = 'Saved to this phone';
  static const notTakenText = 'The camera took no photo. Check the focus.';
  static const busyText = 'The camera is busy. Try again in a moment.';
  static const failedText = 'Could not take a photo.';
  static const liveViewReducedText = 'Live view reduced during download';
  static const otherDownloadText = 'Another download is running';
  static const browsePausedText = 'Browse download paused';
  static const remotePausedText = 'Download paused';
  static const noLiveViewText = 'This camera sends no live view.';
  static const liveViewStoppedText = 'Live view stopped.';
  static const afBoxKey = ValueKey('remote-af-box');

  static String downloadingText(double progress) =>
      'Downloading ${(progress * 100).round()}%';

  static String zoomText(int level) => '$level×';

  static String settingFailedText(RemoteSetting setting) =>
      'Could not change ${settingLabel(setting)}.';

  /// The short name a setting chip shows.
  static String settingLabel(RemoteSetting setting) => switch (setting) {
    RemoteSetting.shutterSpeed => 'Tv',
    RemoteSetting.aperture => 'Av',
    RemoteSetting.iso => 'ISO',
    RemoteSetting.exposureCompensation => 'EV',
    RemoteSetting.whiteBalance => 'WB',
    RemoteSetting.driveMode => 'Drive',
    RemoteSetting.afMode => 'AF',
  };

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) {
      final cubit = RemoteShootingCubit(
        client,
        thumbnailCache: context.read<ThumbnailCache>(),
      );
      // A dead client is not asked; the mode gets a new one.
      if (AttachedClient.allows(context, client)) {
        unawaited(cubit.start());
      } else {
        cubit.detach();
      }
      return cubit;
    },
    child: _RemoteShootingView(client: client),
  );
}

class _RemoteShootingView extends StatefulWidget {
  const _RemoteShootingView({required this.client});

  final CameraClient client;

  @override
  State<_RemoteShootingView> createState() => _RemoteShootingViewState();
}

class _RemoteShootingViewState extends State<_RemoteShootingView> {
  late final AppLifecycleListener _lifecycle;

  RemoteShootingCubit get _cubit => context.read<RemoteShootingCubit>();

  bool get _attached => AttachedClient.allows(context, widget.client);

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onPause: () => unawaited(_cubit.pause()),
      onResume: _resume,
    );
  }

  /// Resumes once the first frame back has been built: in the background
  /// no frames are, so until then the tree may still name a client that
  /// dropped meanwhile. While the camera reconnects there is no client to
  /// resume on, and an app gone to the background again before that frame
  /// stays paused.
  void _resume() {
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      if (mounted &&
          _attached &&
          binding.lifecycleState == AppLifecycleState.resumed) {
        unawaited(_cubit.resume());
      }
    });
    binding.ensureVisualUpdate();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    context.dependOnInheritedWidgetOfExactType<AttachedClient>();
    if (!_attached) _cubit.detach();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<RemoteShootingCubit>().state;
    final attached = _attached;
    final remote = widget.client.remoteControl!;
    return Scaffold(
      appBar: AppBar(
        leading: const ModeBackButton(),
        title: Text(OperatingMode.remoteShooting.label),
        actions: const [UploadStatusIndicator()],
      ),
      floatingActionButton: FilledButton.icon(
        icon: const Icon(Icons.camera),
        label: const Text(RemoteShootingScreen.shutterLabel),
        onPressed: !state.ready || state.triggering || !attached
            ? null
            : () => _trigger(context),
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: remote.liveView == null
                  ? const _NoLiveView()
                  : _LiveViewArea(
                      client: widget.client,
                      state: state,
                      attached: attached,
                    ),
            ),
            if (state.settings.isNotEmpty)
              _SettingsStrip(settings: state.settings, attached: attached),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                Spacing.large,
                Spacing.medium,
                Spacing.large,
                0,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _LatestShot(state: state),
                  const SizedBox(width: Spacing.medium),
                  Expanded(
                    child: _DownloadRow(
                      client: widget.client,
                      state: state,
                      attached: attached,
                    ),
                  ),
                ],
              ),
            ),
            // Room for the shutter, so it covers none of the above.
            const SizedBox(height: _shutterClearance),
          ],
        ),
      ),
    );
  }

  static const _shutterClearance = 80.0;

  Future<void> _trigger(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final String? message;
    try {
      message = switch (await context.read<RemoteShootingCubit>().trigger()) {
        TriggerResult.fired => null,
        TriggerResult.afFailed => RemoteShootingScreen.notTakenText,
        TriggerResult.busy => RemoteShootingScreen.busyText,
        TriggerResult.cancelled => null,
      };
    } on CameraDisconnectedException {
      // The reconnect overlay says what happened.
      return;
    } on Exception {
      _show(messenger, RemoteShootingScreen.failedText);
      return;
    }
    if (message != null) _show(messenger, message);
  }
}

void _show(ScaffoldMessengerState messenger, String message) =>
    messenger.showSnackBar(SnackBar(content: Text(message)));

/// Where live view would be, on a camera that sends none.
class _NoLiveView extends StatelessWidget {
  const _NoLiveView();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ColoredBox(
      color: theme.colorScheme.surfaceContainerLow,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.videocam_off_outlined),
            const SizedBox(height: Spacing.small),
            Text(
              RemoteShootingScreen.noLiveViewText,
              style: theme.textTheme.bodyLarge,
            ),
          ],
        ),
      ),
    );
  }
}

/// The camera's live view: pinch magnifies the frame up to 1:1, then the
/// camera zooms; a tap focuses there.
class _LiveViewArea extends StatefulWidget {
  const _LiveViewArea({
    required this.client,
    required this.state,
    required this.attached,
  });

  final CameraClient client;
  final RemoteShootingState state;
  final bool attached;

  @override
  State<_LiveViewArea> createState() => _LiveViewAreaState();
}

class _LiveViewAreaState extends State<_LiveViewArea> {
  static const _afBoxSize = 64.0;
  static const _afBoxBorder = 2.0;
  static const _bar = Colors.black;
  static const _debugOverlayKey = ValueKey('remote-debug-overlay');

  final _image = ValueNotifier<ui.Image?>(null);
  final _viewer = TransformationController();
  StreamSubscription<Uint8List>? _frames;
  bool _decoding = false;
  bool _disposed = false;
  double _pinchStartScale = 1;
  double _pinchScale = 1;
  Offset _pinchFocus = Offset.zero;

  RemoteControl get _remote => widget.client.remoteControl!;

  RemoteShootingCubit get _cubit => context.read<RemoteShootingCubit>();

  @override
  void initState() {
    super.initState();
    _frames = _cubit.frames.listen(_onFrame);
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_frames?.cancel());
    _image.value?.dispose();
    _image.dispose();
    _viewer.dispose();
    super.dispose();
  }

  /// Decodes one frame at a time; a frame that arrives meanwhile is
  /// dropped, as the next one will be newer anyway.
  void _onFrame(Uint8List jpeg) {
    if (_decoding) return;
    _decoding = true;
    unawaited(_decode(jpeg));
  }

  Future<void> _decode(Uint8List jpeg) async {
    try {
      final codec = await ui.instantiateImageCodec(jpeg);
      final ui.FrameInfo frame;
      try {
        frame = await codec.getNextFrame();
      } finally {
        codec.dispose();
      }
      if (_disposed) {
        frame.image.dispose();
        return;
      }
      final previous = _image.value;
      _image.value = frame.image;
      previous?.dispose();
    } on Exception {
      return;
    } finally {
      _decoding = false;
    }
  }

  Size? get _imageSize {
    final image = _image.value;
    return image == null
        ? null
        : Size(image.width.toDouble(), image.height.toDouble());
  }

  /// Live view shows the full frame: the camera's lowest zoom level, or a
  /// camera that does not zoom.
  bool get _unzoomed {
    final levels = _remote.zoomLevels;
    return levels.isEmpty || widget.state.zoomLevel == levels.first;
  }

  void _onTap(TapUpDetails details, Size box) {
    final image = _imageSize;
    // Magnified, the frame shows a part of the sensor whose place is not
    // known here, so a tap there could focus anywhere.
    if (image == null || !_unzoomed) return;
    final point = liveViewPointAt(details.localPosition, box, image);
    if (point != null) unawaited(_cubit.focusAt(point));
  }

  void _onPinchStart(ScaleStartDetails details) {
    _pinchStartScale = _viewer.value.getMaxScaleOnAxis();
    _pinchScale = 1;
    _pinchFocus = details.localFocalPoint;
  }

  void _onPinchUpdate(ScaleUpdateDetails details) {
    _pinchScale = details.scale;
    _pinchFocus = details.localFocalPoint;
  }

  /// Beyond 1:1, or back below the frame's own size, the camera zooms
  /// around the pinch; the frames then come magnified, so the viewer starts
  /// over.
  ///
  /// Already magnified, as from 5x to 10x, the frame shows an area whose
  /// place on the sensor is not known here, so the pinch cannot be mapped
  /// onto the full frame: the centre is sent instead, meant to keep the
  /// area. Unverified on hardware whether the camera keeps it.
  void _onPinchEnd(Size box, double maxScale) {
    final image = _imageSize;
    final levels = _remote.zoomLevels;
    if (image == null || levels.isEmpty || !widget.attached) return;
    final level = cameraZoomAfterPinch(
      levels: levels,
      current: widget.state.zoomLevel,
      wantedScale: _pinchStartScale * _pinchScale,
      maxViewerScale: maxScale,
    );
    if (level == null) return;
    final center = _unzoomed
        ? liveViewPointAt(_viewer.toScene(_pinchFocus), box, image) ??
              NormalizedPoint.center
        : NormalizedPoint.center;
    _viewer.value = Matrix4.identity();
    unawaited(_cubit.zoom(level, center));
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final view = ColoredBox(
      color: _bar,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final box = constraints.biggest;
          return ValueListenableBuilder(
            valueListenable: _image,
            builder: (context, image, _) {
              final imageSize = _imageSize;
              final maxScale = imageSize == null
                  ? 1.0
                  : oneToOneScale(
                      box,
                      imageSize,
                      MediaQuery.devicePixelRatioOf(context),
                    );
              return Stack(
                fit: StackFit.expand,
                children: [
                  InteractiveViewer(
                    transformationController: _viewer,
                    maxScale: maxScale,
                    onInteractionStart: _onPinchStart,
                    onInteractionUpdate: _onPinchUpdate,
                    onInteractionEnd: (_) => _onPinchEnd(box, maxScale),
                    child: GestureDetector(
                      onTapUp: _remote.canTouchAf && widget.attached
                          ? (details) => _onTap(details, box)
                          : null,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          RawImage(image: image, fit: BoxFit.contain),
                          if (state.afPoint case final point?
                              when imageSize != null)
                            _afBox(context, point, box, imageSize),
                        ],
                      ),
                    ),
                  ),
                  if (state.liveView == LiveViewStatus.failed)
                    _stopped(context),
                  if (state.zoomLevel != 1)
                    Positioned(
                      right: Spacing.medium,
                      top: Spacing.medium,
                      child: ActionChip(
                        avatar: const Icon(Icons.zoom_out),
                        label: Text(
                          RemoteShootingScreen.zoomText(state.zoomLevel),
                        ),
                        onPressed: widget.attached
                            ? () => unawaited(
                                _cubit.zoom(
                                  _remote.zoomLevels.first,
                                  NormalizedPoint.center,
                                ),
                              )
                            : null,
                      ),
                    ),
                ],
              );
            },
          );
        },
      ),
    );
    if (!RemoteShootingScreen.showsDebugOverlay) return view;
    // Outside the frame's builder and keyed, so the chips that come and go
    // never remount it: it owns the session's timing tap.
    return Stack(
      fit: StackFit.expand,
      children: [
        view,
        Positioned(
          key: _debugOverlayKey,
          left: Spacing.small,
          top: Spacing.small,
          child: LiveViewDebugOverlay(client: widget.client, cubit: _cubit),
        ),
      ],
    );
  }

  Widget _afBox(
    BuildContext context,
    NormalizedPoint point,
    Size box,
    Size image,
  ) {
    final rect = containedRect(box, image);
    final colors = Theme.of(context).colorScheme;
    return Positioned(
      left: rect.left + point.x * rect.width - _afBoxSize / 2,
      top: rect.top + point.y * rect.height - _afBoxSize / 2,
      width: _afBoxSize,
      height: _afBoxSize,
      child: IgnorePointer(
        child: DecoratedBox(
          key: RemoteShootingScreen.afBoxKey,
          decoration: BoxDecoration(
            border: Border.all(
              color: widget.state.afFailed ? colors.error : Colors.white,
              width: _afBoxBorder,
            ),
          ),
        ),
      ),
    );
  }

  Widget _stopped(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          RemoteShootingScreen.liveViewStoppedText,
          style: Theme.of(context).textTheme.bodyLarge
              ?.copyWith(color: Colors.white),
        ),
        const SizedBox(height: Spacing.small),
        FilledButton.tonal(
          onPressed: widget.attached ? () => unawaited(_cubit.resume()) : null,
          child: const Text(RemoteShootingScreen.retryLabel),
        ),
      ],
    ),
  );
}

/// One chip per setting the camera reports; a locked one is disabled.
class _SettingsStrip extends StatelessWidget {
  const _SettingsStrip({required this.settings, required this.attached});

  final List<RemoteSettingState> settings;
  final bool attached;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    padding: const EdgeInsets.fromLTRB(
      Spacing.large,
      Spacing.medium,
      Spacing.large,
      0,
    ),
    child: Row(
      children: [
        for (final setting in settings) ...[
          ActionChip(
            avatar: setting.locked ? const Icon(Icons.lock_outline) : null,
            label: Text(
              '${RemoteShootingScreen.settingLabel(setting.setting)} '
              '${setting.value.label}',
            ),
            onPressed: setting.locked || !attached
                ? null
                : () => unawaited(_pick(context, setting)),
          ),
          const SizedBox(width: Spacing.small),
        ],
      ],
    ),
  );

  Future<void> _pick(BuildContext context, RemoteSettingState setting) async {
    final cubit = context.read<RemoteShootingCubit>();
    final messenger = ScaffoldMessenger.of(context);
    final raw = await _SettingSheet.show(context, setting);
    if (raw == null || raw == setting.value.raw) return;
    try {
      await cubit.set(setting.setting, raw);
    } on CameraDisconnectedException {
      // The reconnect overlay says what happened.
    } on Exception {
      _show(messenger, RemoteShootingScreen.settingFailedText(setting.setting));
    } on StateError {
      // Locked on the body meanwhile.
      _show(messenger, RemoteShootingScreen.settingFailedText(setting.setting));
    } on ArgumentError {
      // No longer allowed meanwhile.
      _show(messenger, RemoteShootingScreen.settingFailedText(setting.setting));
    }
  }
}

/// The values a setting allows, the current one marked; returns the raw
/// value picked.
class _SettingSheet extends StatelessWidget {
  const _SettingSheet({required this.setting});

  final RemoteSettingState setting;

  static Future<int?> show(BuildContext context, RemoteSettingState setting) =>
      showModalBottomSheet<int>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (_) => _SettingSheet(setting: setting),
      );

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: Spacing.large),
        child: Text(
          RemoteShootingScreen.settingLabel(setting.setting),
          style: Theme.of(context).textTheme.titleLarge,
        ),
      ),
      Flexible(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final value in setting.allowed)
              ListTile(
                title: Text(value.label),
                selected: value == setting.value,
                trailing: value == setting.value
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.of(context).pop(value.raw),
              ),
          ],
        ),
      ),
    ],
  );
}

/// The latest shot's thumbnail, turned upright.
class _LatestShot extends StatelessWidget {
  const _LatestShot({required this.state});

  static const size = 96.0;

  final RemoteShootingState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final latest = state.latest;
    final thumbnail = state.thumbnail;
    return ClipRRect(
      borderRadius: BorderRadius.circular(Spacing.small),
      child: SizedBox.square(
        dimension: size,
        child: ColoredBox(
          color: theme.colorScheme.surfaceContainerLow,
          child: Center(
            child: switch ((latest, thumbnail)) {
              (null, _) => const Icon(Icons.photo_outlined),
              (_?, null) =>
                state.thumbnailFailed
                    ? const Icon(Icons.broken_image_outlined)
                    : const CircularProgressIndicator(),
              (_?, final thumbnail?) => Semantics(
                // The shot's name shows beside it.
                label: RemoteShootingScreen.latestShotLabel,
                image: true,
                child: RotatedBox(
                  quarterTurns: state.thumbnailTurns,
                  child: Image.memory(
                    thumbnail,
                    gaplessPlayback: true,
                    errorBuilder: (_, _, _) =>
                        const Icon(Icons.broken_image_outlined),
                  ),
                ),
              ),
            },
          ),
        ),
      ),
    );
  }
}

/// Download for the latest shot, with the download that runs or waits.
/// Download is enabled only while [DownloadCubit.accepts] a Remote batch,
/// so not while any batch runs or another origin's batch is paused.
class _DownloadRow extends StatelessWidget {
  const _DownloadRow({
    required this.client,
    required this.state,
    required this.attached,
  });

  final CameraClient client;
  final RemoteShootingState state;
  final bool attached;

  @override
  Widget build(BuildContext context) {
    final downloads = context.watch<DownloadCubit>();
    final download = downloads.state;
    final remote = downloads.origin == DownloadOrigin.remote;
    final liveView = client.remoteControl?.liveView != null;
    final status = switch (download.status) {
      DownloadStatus.running => _Status(
        text: remote
            ? RemoteShootingScreen.downloadingText(download.overallProgress)
            : RemoteShootingScreen.otherDownloadText,
        detail: remote && liveView
            ? RemoteShootingScreen.liveViewReducedText
            : null,
        progress: download.overallProgress,
      ),
      DownloadStatus.paused => _Status(
        text: remote
            ? RemoteShootingScreen.remotePausedText
            : RemoteShootingScreen.browsePausedText,
        progress: download.overallProgress,
        action: TextButton(
          onPressed: attached ? () => downloads.resume(client) : null,
          child: const Text(RemoteShootingScreen.resumeLabel),
        ),
      ),
      _ => null,
    };
    final latest = state.latest;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          latest?.baseName ?? RemoteShootingScreen.noShotText,
          style: Theme.of(context).textTheme.bodyLarge,
        ),
        const SizedBox(height: Spacing.small),
        if (status != null) ...[status, const SizedBox(height: Spacing.small)],
        _DownloadButton(
          client: client,
          state: state,
          enabled:
              attached &&
              !downloads.state.isActive &&
              downloads.accepts(DownloadOrigin.remote),
        ),
      ],
    );
  }
}

class _DownloadButton extends StatelessWidget {
  const _DownloadButton({
    required this.client,
    required this.state,
    required this.enabled,
  });

  final CameraClient client;
  final RemoteShootingState state;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final format = context.select<SettingsCubit, DownloadFormat>(
      (cubit) => cubit.state.format,
    );
    final history = context.watch<DownloadHistoryCubit>();
    final latest = state.latest;
    final files = latest?.filesFor(format) ?? const [];
    final saved =
        latest != null &&
        history.isDownloaded(cameraKeyOf(client.deviceInfo), files);
    return Row(
      children: [
        Expanded(
          child: saved
              ? const Row(
                  children: [
                    Icon(Icons.check_circle_outline),
                    SizedBox(width: Spacing.small),
                    Flexible(child: Text(RemoteShootingScreen.savedText)),
                  ],
                )
              : const SizedBox.shrink(),
        ),
        OutlinedButton.icon(
          icon: const Icon(Icons.download),
          label: const Text(RemoteShootingScreen.downloadLabel),
          onPressed:
              latest == null || !state.downloadable || files.isEmpty || !enabled
              ? null
              : () => unawaited(
                  context.read<DownloadCubit>().start(
                    client,
                    [latest],
                    format,
                    chunkSize: remoteDownloadChunkSize,
                    origin: DownloadOrigin.remote,
                  ),
                ),
        ),
      ],
    );
  }
}

class _Status extends StatelessWidget {
  const _Status({
    required this.text,
    required this.progress,
    this.detail,
    this.action,
  });

  final String text;
  final String? detail;
  final double progress;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final detail = this.detail;
    final action = this.action;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(text),
              if (detail != null)
                Text(detail, style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: Spacing.extraSmall),
              LinearProgressIndicator(value: progress),
            ],
          ),
        ),
        if (action != null) ...[const SizedBox(width: Spacing.medium), action],
      ],
    );
  }
}
