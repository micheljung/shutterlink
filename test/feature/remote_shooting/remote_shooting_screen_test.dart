import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:shutterlink/data/download_history.dart';
import 'package:shutterlink/data/settings_repository.dart';
import 'package:shutterlink/feature/download/download_cubit.dart';
import 'package:shutterlink/feature/download/download_state.dart';
import 'package:shutterlink/feature/gallery/photo_group.dart';
import 'package:shutterlink/feature/gallery/thumbnail_cache.dart';
import 'package:shutterlink/feature/history/download_history_cubit.dart';
import 'package:shutterlink/feature/mode/attached_client.dart';
import 'package:shutterlink/feature/mode/mode_cubit.dart';
import 'package:shutterlink/feature/remote_shooting/live_view_debug_overlay.dart';
import 'package:shutterlink/feature/remote_shooting/remote_shooting_cubit.dart';
import 'package:shutterlink/feature/remote_shooting/remote_shooting_screen.dart';
import 'package:shutterlink/feature/sessions/sessions_upload_cubit.dart';
import 'package:shutterlink/feature/settings/settings_cubit.dart';
import 'package:shutterlink/feature/settings/upload_settings_cubit.dart';
import 'package:shutterlink/feature/upload/upload_status_cubit.dart';
import 'package:shutterlink/ptp/camera_profile.dart';
import 'package:shutterlink/ptp/canon/canon_constants.dart';
import 'package:shutterlink/ptp/canon/canon_eos_profile.dart';
import 'package:shutterlink/ptp/profile_registry.dart';
import 'package:shutterlink/ptp/ptp_camera_client.dart';
import 'package:shutterlink/ptp/ptp_session.dart';
import 'package:shutterlink/ptp/remote_control.dart';
import 'package:shutterlink/ptpip/camera_client.dart';
import 'package:shutterlink/usb/usb_camera_client.dart';
import 'package:shutterlink/usb/usb_pipe.dart';

import '../../fakes/exif_jpeg.dart';
import '../../fakes/fake_camera_client.dart';
import '../../fakes/fake_ptp_device.dart';
import '../../fakes/fake_remote_control.dart';
import '../../fakes/fake_usb_pipe.dart';
import '../../ptpip/fake_camera.dart'
    show testPollInterval, testResponseTimeout;

class _MockSettingsCubit extends MockCubit<SettingsState>
    implements SettingsCubit {}

class _MockUploadSettingsCubit extends MockCubit<UploadSettingsState>
    implements UploadSettingsCubit {}

class _MockUploadStatusCubit extends MockCubit<UploadStatusState>
    implements UploadStatusCubit {}

class _MockSessionsUploadCubit extends MockCubit<SessionsUploadState>
    implements SessionsUploadCubit {}

const _pollInterval = Duration(milliseconds: 5);
const _maxPolls = 2000;

void main() {
  late Directory root;
  late Directory work;
  late RecordingPhotoSaver saver;
  late DownloadHistoryRepository history;
  late DownloadCubit downloads;
  late DownloadHistoryCubit historyCubit;
  late FakeCameraClient client;
  late FakeRemoteControl remote;
  late MemoryThumbnailCache thumbnailCache;

  setUp(() async {
    thumbnailCache = MemoryThumbnailCache();
    root = Directory.systemTemp.createTempSync('remote_screen');
    work = Directory(p.join(root.path, 'work'));
    saver = RecordingPhotoSaver();
    history = DownloadHistoryRepository(
      File(p.join(root.path, DownloadHistoryRepository.fileName)),
    );
    downloads = DownloadCubit(
      saver: saver,
      workDirectory: work,
      history: history,
    );
    historyCubit = DownloadHistoryCubit(history);
    remote = FakeRemoteControl();
    client = FakeCameraClient([cameraObject(1, 'IMG_0001.JPG')])
      ..remoteControl = remote
      // Turning thumbnails upright has tests of its own.
      ..thumbnailsUpright = true;
    // The shot lands on the card as the release fires.
    remote.onFired = () {
      final handle = client.objects.length + 1;
      client.objects.add(
        cameraObject(handle, 'IMG_${handle.toString().padLeft(4, '0')}.JPG'),
      );
    };
  });

  tearDown(() async {
    await downloads.close();
    await historyCubit.close();
    root.deleteSync(recursive: true);
  });

  Future<void> pumpUntil(WidgetTester tester, bool Function() condition) async {
    for (var i = 0; i < _maxPolls && !condition(); i++) {
      await tester.runAsync(() => Future<void>.delayed(_pollInterval));
      await tester.pump();
    }
    expect(condition(), isTrue);
  }

  Future<void> pumpScreen(
    WidgetTester tester, {
    bool attached = true,
    bool shown = true,
    CameraClient? camera,
  }) async {
    final shownClient = camera ?? client;
    final settings = _MockSettingsCubit();
    when(() => settings.state)
        .thenReturn(const SettingsState(format: DownloadFormat.jpeg));
    final uploadSettings = _MockUploadSettingsCubit();
    when(() => uploadSettings.state).thenReturn(const UploadSettingsState());
    final uploads = _MockUploadStatusCubit();
    when(() => uploads.state).thenReturn(const UploadStatusState());
    final sessions = _MockSessionsUploadCubit();
    when(() => sessions.state).thenReturn(const SessionsUploadState());
    final modes = ModeCubit();
    addTearDown(modes.close);
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          RepositoryProvider<ThumbnailCache>.value(value: thumbnailCache),
          BlocProvider<ModeCubit>.value(value: modes),
          BlocProvider<SettingsCubit>.value(value: settings),
          BlocProvider<UploadSettingsCubit>.value(value: uploadSettings),
          BlocProvider<UploadStatusCubit>.value(value: uploads),
          BlocProvider<SessionsUploadCubit>.value(value: sessions),
          BlocProvider<DownloadCubit>.value(value: downloads),
          BlocProvider<DownloadHistoryCubit>.value(value: historyCubit),
        ],
        child: MaterialApp(
          home: AttachedClient(
            client: attached ? shownClient : null,
            child: shown
                ? RemoteShootingScreen(client: shownClient)
                : const SizedBox.shrink(),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Finder button(String label) => find.ancestor(
    of: find.text(label),
    matching: find.byWidgetPredicate((widget) => widget is ButtonStyleButton),
  );

  bool enabled(WidgetTester tester, String label) =>
      tester.widget<ButtonStyleButton>(button(label)).onPressed != null;

  /// Fires the shutter and waits until the shot may be downloaded.
  Future<void> shoot(WidgetTester tester) async {
    await tester.tap(find.text(RemoteShootingScreen.shutterLabel));
    await tester.pump();
    await tester.pump(RemoteShootingCubit.defaultSettleDelay);
  }

  /// A Browse batch of [camera]'s photos that pauses after one chunk.
  Future<void> pausedBrowseBatch(WidgetTester tester) async {
    final camera = FakeCameraClient([
      cameraObject(40, 'IMG_0040.JPG'),
    ], disconnectAfterChunks: 1);
    await tester.runAsync(
      () => downloads.start(
        camera,
        groupPhotos(camera.objects),
        DownloadFormat.jpeg,
      ),
    );
    expect(downloads.state.status, DownloadStatus.paused);
    await tester.pump();
  }

  List<FileSystemEntity> partialFiles() =>
      work.existsSync() ? work.listSync(recursive: true) : const [];

  testWidgets('before a shot there is nothing to download', (tester) async {
    await pumpScreen(tester);

    expect(find.text(RemoteShootingScreen.noShotText), findsOneWidget);
    expect(enabled(tester, RemoteShootingScreen.downloadLabel), isFalse);
    expect(enabled(tester, RemoteShootingScreen.shutterLabel), isTrue);
  });

  testWidgets('the shutter shows the shot, then Download', (tester) async {
    await pumpScreen(tester);
    await tester.tap(find.text(RemoteShootingScreen.shutterLabel));
    await tester.pump();

    expect(remote.triggers, 1);
    expect(find.text(RemoteShootingScreen.noShotText), findsNothing);
    expect(find.text('IMG_0002'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RemoteShootingScreen.latestShotLabel),
      findsOneWidget,
    );
    expect(find.byType(Image), findsOneWidget);
    expect(client.thumbnailUrgency, [true]);
    expect(enabled(tester, RemoteShootingScreen.downloadLabel), isFalse);

    await tester.pump(RemoteShootingCubit.defaultSettleDelay);
    expect(enabled(tester, RemoteShootingScreen.downloadLabel), isTrue);
  });

  testWidgets('a shot shows its name while its thumbnail loads', (
    tester,
  ) async {
    final gate = client.thumbnailGate = Completer<void>();
    await pumpScreen(tester);

    await tester.tap(find.text(RemoteShootingScreen.shutterLabel));
    await tester.pump();

    expect(find.text('IMG_0002'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(Image), findsNothing);

    gate.complete();
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('a thumbnail that fails twice shows as broken', (tester) async {
    client.failThumbnails = 2;
    await pumpScreen(tester);

    await tester.tap(find.text(RemoteShootingScreen.shutterLabel));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.pump(RemoteShootingCubit.thumbnailRetryDelay);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
    expect(find.text('IMG_0002'), findsOneWidget);
  });

  testWidgets('the shutter is off until the baseline is taken', (tester) async {
    final gate = client.newestFolderGate = Completer<void>();
    await pumpScreen(tester);
    expect(enabled(tester, RemoteShootingScreen.shutterLabel), isFalse);

    gate.complete();
    // The baseline lands after the first frame; the second shows it.
    await tester.pump();
    await tester.pump();
    expect(enabled(tester, RemoteShootingScreen.shutterLabel), isTrue);
  });

  testWidgets('the shutter is off while a trigger runs', (tester) async {
    final gate = remote.triggerGate = Completer<void>();
    await pumpScreen(tester);

    await tester.tap(find.text(RemoteShootingScreen.shutterLabel));
    await tester.pump();
    expect(enabled(tester, RemoteShootingScreen.shutterLabel), isFalse);

    gate.complete();
    await tester.pump();
    expect(enabled(tester, RemoteShootingScreen.shutterLabel), isTrue);
  });

  for (final (result, text) in [
    (TriggerResult.afFailed, RemoteShootingScreen.notTakenText),
    (TriggerResult.busy, RemoteShootingScreen.busyText),
  ]) {
    testWidgets('a trigger answering ${result.name} says so', (tester) async {
      remote.results.add(result);
      await pumpScreen(tester);

      await tester.tap(find.text(RemoteShootingScreen.shutterLabel));
      await tester.pump();

      expect(find.text(text), findsOneWidget);
      expect(find.text(RemoteShootingScreen.noShotText), findsOneWidget);
    });
  }

  testWidgets('a cancelled trigger says nothing', (tester) async {
    remote.results.add(TriggerResult.cancelled);
    await pumpScreen(tester);

    await tester.tap(find.text(RemoteShootingScreen.shutterLabel));
    await tester.pump();

    expect(find.byType(SnackBar), findsNothing);
    expect(find.text(RemoteShootingScreen.noShotText), findsOneWidget);
  });

  testWidgets('a failing trigger says so', (tester) async {
    remote.failure = const PtpResponseException(0x9128, 0x2002);
    await pumpScreen(tester);

    await tester.tap(find.text(RemoteShootingScreen.shutterLabel));
    await tester.pump();

    expect(find.text(RemoteShootingScreen.failedText), findsOneWidget);
  });

  testWidgets('a trigger cut off by a disconnect says nothing itself', (
    tester,
  ) async {
    remote.failure = const CameraDisconnectedException();
    await pumpScreen(tester);

    await tester.tap(find.text(RemoteShootingScreen.shutterLabel));
    await tester.pump();

    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('while reconnecting nothing is asked of the client', (
    tester,
  ) async {
    await pumpScreen(tester, attached: false);

    expect(enabled(tester, RemoteShootingScreen.shutterLabel), isFalse);
    expect(enabled(tester, RemoteShootingScreen.downloadLabel), isFalse);
  });

  testWidgets('Download saves the shot in 256 KiB chunks, once', (
    tester,
  ) async {
    await pumpScreen(tester);
    await shoot(tester);

    await tester.tap(find.text(RemoteShootingScreen.downloadLabel));
    await pumpUntil(
      tester,
      () => downloads.state.status == DownloadStatus.completed,
    );
    await pumpUntil(
      tester,
      () => find.text(RemoteShootingScreen.savedText).evaluate().isNotEmpty,
    );

    expect(downloads.origin, DownloadOrigin.remote);
    expect(downloads.chunkSize, remoteDownloadChunkSize);
    expect(client.downloadChunkSizes[2], [remoteDownloadChunkSize]);
    expect(saver.saved, [(jpeg: 'IMG_0002.JPG', raw: null)]);

    // A second tap is skipped.
    await tester.tap(find.text(RemoteShootingScreen.downloadLabel));
    await pumpUntil(
      tester,
      () =>
          downloads.state.status == DownloadStatus.completed &&
          downloads.state.alreadyDownloaded.isNotEmpty,
    );
    expect(downloads.state.alreadyDownloaded.single.jpeg?.handle, 2);
    expect(saver.saved, hasLength(1));
    expect(client.downloadChunkSizes[2], hasLength(1));
  });

  testWidgets('a running Remote download shows its progress and says live '
      'view is reduced', (tester) async {
    remote = FakeRemoteControl(liveView: FakeLiveView())
      ..onFired = remote.onFired;
    client.remoteControl = remote;
    client.chunkGate = Completer<void>();
    await pumpScreen(tester);
    await shoot(tester);

    await tester.tap(find.text(RemoteShootingScreen.downloadLabel));
    await pumpUntil(tester, () => client.requestedOffsets.isNotEmpty);

    expect(find.textContaining('Downloading'), findsOneWidget);
    expect(find.text(RemoteShootingScreen.liveViewReducedText), findsOneWidget);
    expect(enabled(tester, RemoteShootingScreen.downloadLabel), isFalse);

    client.chunkGate!.complete();
    client.chunkGate = null;
    await pumpUntil(
      tester,
      () => downloads.state.status == DownloadStatus.completed,
    );
  });

  testWidgets('Browse download running: Download is off and says why', (
    tester,
  ) async {
    final browse = FakeCameraClient([cameraObject(40, 'IMG_0040.JPG')])
      ..chunkGate = Completer<void>();
    await pumpScreen(tester);
    await shoot(tester);
    unawaited(
      downloads.start(browse, groupPhotos(browse.objects), DownloadFormat.jpeg),
    );
    await pumpUntil(tester, () => browse.requestedOffsets.isNotEmpty);

    expect(find.text(RemoteShootingScreen.otherDownloadText), findsOneWidget);
    expect(find.text(RemoteShootingScreen.liveViewReducedText), findsNothing);
    expect(enabled(tester, RemoteShootingScreen.downloadLabel), isFalse);
    await tester.tap(find.text(RemoteShootingScreen.downloadLabel));
    await tester.pump();

    expect(downloads.origin, DownloadOrigin.browse);
    expect(downloads.state.status, DownloadStatus.running);
    expect(client.requestedOffsets, isEmpty);
    expect(find.text(RemoteShootingScreen.otherDownloadText), findsOneWidget);

    browse.chunkGate!.complete();
    browse.chunkGate = null;
    await pumpUntil(
      tester,
      () => downloads.state.status == DownloadStatus.completed,
    );
  });

  testWidgets('Browse download paused: Download is off, the batch stays, '
      'and Resume continues it', (tester) async {
    await pumpScreen(tester);
    await pausedBrowseBatch(tester);
    final partial = partialFiles();
    expect(partial.whereType<File>(), isNotEmpty);
    await shoot(tester);

    expect(find.text(RemoteShootingScreen.browsePausedText), findsOneWidget);
    expect(enabled(tester, RemoteShootingScreen.downloadLabel), isFalse);
    await tester.tap(find.text(RemoteShootingScreen.downloadLabel));
    await tester.runAsync(pumpEventQueue);
    await tester.pump();

    expect(downloads.state.status, DownloadStatus.paused);
    expect(downloads.origin, DownloadOrigin.browse);
    expect(downloads.chunkSize, isNull);
    expect(client.requestedOffsets, isEmpty);
    expect(
      partialFiles().map((file) => file.path),
      partial.map((file) => file.path),
    );
    expect(find.text(RemoteShootingScreen.browsePausedText), findsOneWidget);

    // Resume continues the Browse batch on the camera at hand.
    client.objects.add(cameraObject(40, 'IMG_0040.JPG'));
    await tester.tap(find.text(RemoteShootingScreen.resumeLabel));
    await pumpUntil(
      tester,
      () => downloads.state.status == DownloadStatus.completed,
    );
    expect(downloads.origin, DownloadOrigin.browse);
    expect(client.requestedOffsets[40], [fakeChunkSize]);
    expect(saver.saved, [(jpeg: 'IMG_0040.JPG', raw: null)]);
  });

  testWidgets('a paused Remote download offers Resume only', (tester) async {
    client =
        FakeCameraClient([
            cameraObject(1, 'IMG_0001.JPG'),
          ], disconnectAfterChunks: 1)
          ..remoteControl = remote
          ..thumbnailsUpright = true;
    await pumpScreen(tester);
    await shoot(tester);

    await tester.tap(find.text(RemoteShootingScreen.downloadLabel));
    await pumpUntil(
      tester,
      () => downloads.state.status == DownloadStatus.paused,
    );

    expect(find.text(RemoteShootingScreen.remotePausedText), findsOneWidget);
    expect(button(RemoteShootingScreen.resumeLabel), findsOneWidget);
    expect(enabled(tester, RemoteShootingScreen.downloadLabel), isFalse);
  });

  group('live view', () {
    late FakeLiveView liveView;

    setUp(() {
      liveView = FakeLiveView();
      final onFired = remote.onFired;
      client.remoteControl = remote = FakeRemoteControl(
        liveView: liveView,
        canTouchAf: true,
        zoomLevels: const [1, 5, 10],
      )..onFired = onFired;
    });

    /// A [width] x [height] PNG; frames decode whatever the codec takes.
    Future<Uint8List> image(WidgetTester tester, int width, int height) async {
      final bytes = await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawRect(
          Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
          Paint()..color = const Color(0xFF808080),
        );
        final picture = recorder.endRecording();
        final image = await picture.toImage(width, height);
        picture.dispose();
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        return data!.buffer.asUint8List();
      });
      return bytes!;
    }

    Future<void> moveThrough(
      WidgetTester tester,
      List<AppLifecycleState> states,
    ) async {
      for (final state in states) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
    }

    Future<void> background(WidgetTester tester) => moveThrough(tester, const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]);

    Future<void> foreground(WidgetTester tester) => moveThrough(tester, const [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]);

    ui.Image? shown(WidgetTester tester) =>
        tester.widget<RawImage>(find.byType(RawImage)).image;

    /// Sends [frame] and waits until the screen shows something else.
    Future<ui.Image> showFrame(WidgetTester tester, Uint8List frame) async {
      final before = shown(tester);
      liveView.add(frame);
      await pumpUntil(tester, () => shown(tester) != before);
      return shown(tester)!;
    }

    /// Two fingers moving apart around [center], well past 1:1.
    Future<void> pinchOut(WidgetTester tester, Offset center) async {
      final one = await tester.startGesture(center - const Offset(10, 0));
      final two = await tester.startGesture(
        center + const Offset(10, 0),
        pointer: 2,
      );
      await tester.pump();
      for (var step = 1; step <= 10; step++) {
        await one.moveTo(center - Offset(10.0 + step * 10, 0));
        await two.moveTo(center + Offset(10.0 + step * 10, 0));
        await tester.pump();
      }
      await one.up();
      await two.up();
      await tester.pump();
    }

    Rect frameRect(WidgetTester tester) {
      // A 3:2 frame, centred in the area it fills.
      final area = tester.getRect(find.byType(RawImage));
      final height = area.height;
      final width = height * 3 / 2;
      expect(width, lessThan(area.width));
      return Rect.fromCenter(center: area.center, width: width, height: height);
    }

    testWidgets('frames show one at a time, each replacing and disposing '
        'the last; one that comes while another decodes is dropped', (
      tester,
    ) async {
      final small = await image(tester, 3, 2);
      final large = await image(tester, 6, 4);
      await pumpScreen(tester);
      expect(shown(tester), isNull);

      final first = await showFrame(tester, small);
      expect(first.width, 3);

      liveView
        ..add(large)
        ..add(small);
      await pumpUntil(tester, () => shown(tester) != first);
      await tester.runAsync(() => Future<void>.delayed(_pollInterval * 4));
      await tester.pump();

      expect(shown(tester)!.width, 6);
      expect(first.debugDisposed, isTrue);
    });

    testWidgets('a tap on the frame focuses there and shows the AF box, red '
        'once focus fails', (tester) async {
      final frame = await image(tester, 3, 2);
      await pumpScreen(tester);
      await showFrame(tester, frame);
      final rect = frameRect(tester);

      await tester.tapAt(
        Offset(rect.left + rect.width / 4, rect.top + rect.height * 3 / 4),
      );
      await tester.pump();

      final point = remote.focusPoints.single;
      expect(point.x, closeTo(0.25, 0.01));
      expect(point.y, closeTo(0.75, 0.01));
      final box = find.byKey(RemoteShootingScreen.afBoxKey);
      expect(box, findsOneWidget);
      Color borderColor() =>
          ((tester.widget<DecoratedBox>(box).decoration as BoxDecoration)
                      .border!
                  as Border)
              .top
              .color;
      expect(borderColor(), Colors.white);

      remote.callFailure = const PtpResponseException(0x9154, 0x2002);
      await tester.tapAt(rect.center);
      await tester.pump();

      final theme = Theme.of(tester.element(box));
      expect(borderColor(), theme.colorScheme.error);
    });

    testWidgets('a tap beside the frame, or before one shows, does not focus', (
      tester,
    ) async {
      final frame = await image(tester, 3, 2);
      await pumpScreen(tester);
      await tester.tapAt(tester.getCenter(find.byType(RawImage)));
      await tester.pump();
      expect(remote.focusPoints, isEmpty);

      await showFrame(tester, frame);
      final rect = frameRect(tester);
      await tester.tapAt(Offset(rect.left - 10, rect.center.dy));
      await tester.pump();

      expect(remote.focusPoints, isEmpty);
      expect(find.byKey(RemoteShootingScreen.afBoxKey), findsNothing);
    });

    testWidgets('a shot the camera could not focus turns the AF box red', (
      tester,
    ) async {
      final frame = await image(tester, 3, 2);
      await pumpScreen(tester);
      await showFrame(tester, frame);
      await tester.tapAt(frameRect(tester).center);
      await tester.pump();

      remote.results.add(TriggerResult.afFailed);
      await tester.tap(find.text(RemoteShootingScreen.shutterLabel));
      await tester.pump();

      final decoration =
          tester
                  .widget<DecoratedBox>(
                    find.byKey(RemoteShootingScreen.afBoxKey),
                  )
                  .decoration
              as BoxDecoration;
      expect(
        (decoration.border! as Border).top.color,
        Theme.of(tester.element(find.byType(RawImage))).colorScheme.error,
      );
    });

    testWidgets('a pinch past 1:1 zooms the camera around it; the chip '
        'zooms back out', (tester) async {
      // A frame smaller than the screen is at 1:1 already.
      final frame = await image(tester, 3, 2);
      await pumpScreen(tester);
      await showFrame(tester, frame);
      await pinchOut(tester, frameRect(tester).center);

      final (level, point) = remote.zooms.single;
      expect(level, 5);
      expect(point.x, closeTo(0.5, 0.01));
      expect(point.y, closeTo(0.5, 0.01));
      expect(find.text(RemoteShootingScreen.zoomText(5)), findsOneWidget);

      await tester.tap(find.text(RemoteShootingScreen.zoomText(5)));
      await tester.pump();
      expect(remote.zooms.last.$1, 1);
      expect(find.text(RemoteShootingScreen.zoomText(5)), findsNothing);
    });

    testWidgets('a pinch from 5x to 10x keeps the magnified area, as it '
        'cannot be placed on the full frame', (tester) async {
      final frame = await image(tester, 3, 2);
      await pumpScreen(tester);
      await showFrame(tester, frame);
      final rect = frameRect(tester);
      final aside = rect.center + Offset(rect.width / 4, rect.height / 4);

      await pinchOut(tester, aside);
      expect(remote.zooms.single.$1, 5);
      expect(remote.zooms.single.$2, isNot(NormalizedPoint.center));

      await pinchOut(tester, aside);
      expect(remote.zooms.last, (10, NormalizedPoint.center));
    });

    testWidgets('a live view that stops can be restarted', (tester) async {
      await pumpScreen(tester);
      expect(liveView.calls, ['start']);

      liveView.addError(const PtpResponseException(0x9153, 0x2002));
      await tester.pump();
      expect(find.text(RemoteShootingScreen.liveViewStoppedText), findsOne);

      await tester.tap(find.text(RemoteShootingScreen.retryLabel));
      await tester.pump();
      expect(liveView.calls, ['start', 'start']);
      expect(find.text(RemoteShootingScreen.liveViewStoppedText), findsNothing);
    });

    testWidgets('the debug overlay shows the fps outside release builds', (
      tester,
    ) async {
      await pumpScreen(tester);
      expect(find.textContaining('FPS'), findsOneWidget);
    });

    testWidgets('the debug overlay shows the live-view counters, copies the '
        'stats and resets them', (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      liveView.counters = const LiveViewCounters(
        notReady: 12,
        busy: 3,
        errors: 2,
        watchdogAborts: 1,
      );
      await pumpScreen(tester);

      for (final line in [
        'Not ready 12',
        'Busy      3',
        'Errors    2',
        'Watchdog  1',
      ]) {
        expect(find.textContaining(line), findsOneWidget);
      }

      await tester.tap(find.text(LiveViewDebugOverlay.copyLabel));
      await tester.pump();
      expect(copied.single, contains('Not ready 12'));
      expect(copied.single, contains('FPS'));

      await showFrame(tester, await image(tester, 3, 2));
      await tester.pump(const Duration(seconds: 1));
      final cubit = tester
          .element(find.byType(LiveViewDebugOverlay))
          .read<RemoteShootingCubit>();
      expect(cubit.averageFps, greaterThan(0));

      await tester.tap(find.text(LiveViewDebugOverlay.resetLabel));
      await tester.pump();
      expect(liveView.counters, LiveViewCounters.zero);
      expect(find.textContaining('Not ready 0'), findsOneWidget);
      expect(cubit.averageFps, 0);
    });

    testWidgets('screenshots can hide the debug overlay', (tester) async {
      RemoteShootingScreen.showsDebugOverlay = false;
      addTearDown(() => RemoteShootingScreen.showsDebugOverlay = true);
      await pumpScreen(tester);
      expect(find.textContaining('FPS'), findsNothing);
    });

    testWidgets('leaving the screen stops live view and closes the remote', (
      tester,
    ) async {
      await pumpScreen(tester);
      expect(remote.calls, ['open']);

      await pumpScreen(tester, shown: false);
      await tester.pump();

      expect(liveView.calls, ['start', 'stop']);
      expect(remote.calls, ['open', 'close']);
    });

    testWidgets('the background hands the camera back; the foreground takes '
        'it again', (tester) async {
      await pumpScreen(tester);

      await background(tester);
      expect(liveView.calls, ['start', 'stop']);
      expect(remote.calls, ['open', 'close']);

      await foreground(tester);
      expect(liveView.calls, ['start', 'stop', 'start']);
      expect(remote.calls, ['open', 'close', 'open']);
    });

    testWidgets('a foreground left again before its first frame stays '
        'handed back', (tester) async {
      await pumpScreen(tester);
      await background(tester);

      for (final state in const [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();

      expect(liveView.calls, ['start', 'stop', 'stop']);
      expect(remote.calls, ['open', 'close', 'close']);
    });

    testWidgets('while reconnecting, the foreground and leaving ask nothing '
        'of the dead client', (tester) async {
      await pumpScreen(tester);
      await background(tester);
      final calls = [...remote.calls];
      final liveViewCalls = [...liveView.calls];

      await pumpScreen(tester, attached: false);
      await foreground(tester);
      await pumpScreen(tester, attached: false, shown: false);
      await tester.pump();

      expect(remote.calls, calls);
      expect(liveView.calls, liveViewCalls);
    });

    testWidgets('a screen opened while reconnecting asks nothing', (
      tester,
    ) async {
      await pumpScreen(tester, attached: false);
      await pumpScreen(tester, attached: false, shown: false);

      expect(remote.calls, isEmpty);
      expect(liveView.calls, isEmpty);
      expect(client.requestedOffsets, isEmpty);
    });
  });

  /// A Canon over USB with live view and zoom, as the timing tap needs a
  /// real session.
  Future<PtpCameraClient> connectCanon(WidgetTester tester) async {
    final connecting = connectUsb(
      BulkLink(
        FakeUsbPipe(
          FakePtpDevice(
            supportedOperations: const [
              ...FakePtpDevice.defaultOperations,
              CanonEosOperation.setDevicePropValueEx,
              CanonEosOperation.getViewFinderData,
              CanonEosOperation.zoom,
              CanonEosOperation.zoomPosition,
            ],
          ),
        ),
      ),
      registry: ProfileRegistry([const CanonEosProfile()]),
      responseTimeout: testResponseTimeout,
      options: const ProfileOptions(eventPollInterval: testPollInterval),
    );
    PtpCameraClient? connected;
    unawaited(connecting.then((client) => connected = client));
    for (var i = 0; i < 100 && connected == null; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    return connected!;
  }

  testWidgets('the debug overlay keeps the session timing tap while the zoom '
      'chip comes and goes', (tester) async {
    final camera = await connectCanon(tester);
    expect(camera.remoteControl!.zoomLevels, isNotEmpty);
    await pumpScreen(tester, camera: camera);
    final overlay = tester.state(find.byType(LiveViewDebugOverlay));
    final cubit = tester
        .element(find.byType(LiveViewDebugOverlay))
        .read<RemoteShootingCubit>();
    void expectTapOwned() =>
        expect(() => camera.session.onTiming = (_, _) {}, throwsAssertionError);
    expectTapOwned();

    unawaited(cubit.zoom(5, NormalizedPoint.center));
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pump();
    expect(find.text(RemoteShootingScreen.zoomText(5)), findsOneWidget);
    expect(tester.state(find.byType(LiveViewDebugOverlay)), same(overlay));
    expectTapOwned();

    unawaited(cubit.zoom(1, NormalizedPoint.center));
    await tester.pump(const Duration(milliseconds: 10));
    await tester.pump();
    expect(find.text(RemoteShootingScreen.zoomText(5)), findsNothing);
    expect(tester.state(find.byType(LiveViewDebugOverlay)), same(overlay));
    expectTapOwned();

    await pumpScreen(tester, camera: camera, shown: false);
    unawaited(camera.close());
    await tester.pump(const Duration(seconds: 1));
  }, timeout: const Timeout(Duration(seconds: 30)));

  testWidgets('the debug overlay leaves a timing tap another owner set '
      'once it is gone', (tester) async {
    final camera = await connectCanon(tester);
    await pumpScreen(tester, camera: camera);
    void other(int _, PtpTiming _) {}
    camera.session
      ..onTiming = null
      ..onTiming = other;

    await pumpScreen(tester, camera: camera, shown: false);

    expect(camera.session.onTiming, same(other));
    unawaited(camera.close());
    await tester.pump(const Duration(seconds: 1));
  }, timeout: const Timeout(Duration(seconds: 30)));

  group('without live view, as on the demo camera', () {
    testWidgets('a placeholder stands in; shutter and shot stay', (
      tester,
    ) async {
      await pumpScreen(tester);

      expect(find.text(RemoteShootingScreen.noLiveViewText), findsOneWidget);
      expect(find.byType(RawImage), findsNothing);
      expect(find.byType(InteractiveViewer), findsNothing);
      expect(enabled(tester, RemoteShootingScreen.shutterLabel), isTrue);
      expect(find.text(RemoteShootingScreen.noShotText), findsOneWidget);
    });
  });

  group('settings', () {
    const iso = RemoteSettingState(
      setting: RemoteSetting.iso,
      value: RemoteSettingValue(0x58, '400'),
      allowed: [
        RemoteSettingValue(0x48, '100'),
        RemoteSettingValue(0x58, '400'),
      ],
      locked: false,
    );
    const tv = RemoteSettingState(
      setting: RemoteSetting.shutterSpeed,
      value: RemoteSettingValue(0x60, '1/60'),
      allowed: [RemoteSettingValue(0x60, '1/60')],
      locked: true,
    );

    Finder chip(String label) =>
        find.ancestor(of: find.text(label), matching: find.byType(ActionChip));

    testWidgets('a chip per setting; a locked one is disabled', (tester) async {
      remote.states
        ..[RemoteSetting.iso] = iso
        ..[RemoteSetting.shutterSpeed] = tv;
      await pumpScreen(tester);

      expect(tester.widget<ActionChip>(chip('Tv 1/60')).onPressed, isNull);
      expect(
        find.descendant(
          of: chip('Tv 1/60'),
          matching: find.byIcon(Icons.lock_outline),
        ),
        findsOneWidget,
      );
      expect(tester.widget<ActionChip>(chip('ISO 400')).onPressed, isNotNull);
    });

    testWidgets('a chip opens the allowed values; a pick is sent', (
      tester,
    ) async {
      remote.states[RemoteSetting.iso] = iso;
      await pumpScreen(tester);

      await tester.tap(chip('ISO 400'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, '100'), findsOneWidget);
      expect(find.widgetWithIcon(ListTile, Icons.check), findsOneWidget);

      await tester.tap(find.widgetWithText(ListTile, '100'));
      await tester.pumpAndSettle();
      expect(remote.sets, [(RemoteSetting.iso, 0x48)]);
    });

    testWidgets('a change made on the body shows', (tester) async {
      remote.states[RemoteSetting.iso] = iso;
      await pumpScreen(tester);

      remote.report(
        const RemoteSettingState(
          setting: RemoteSetting.iso,
          value: RemoteSettingValue(0x48, '100'),
          allowed: [RemoteSettingValue(0x48, '100')],
          locked: true,
        ),
      );
      await tester.pump();

      expect(find.text('ISO 100'), findsOneWidget);
      expect(tester.widget<ActionChip>(chip('ISO 100')).onPressed, isNull);
    });

    for (final failure in <Object>[
      const PtpResponseException(0x9110, 0x2019),
      StateError('locked'),
      ArgumentError('not allowed'),
    ]) {
      testWidgets('a change the camera refuses says so '
          '(${failure.runtimeType})', (tester) async {
        remote.states[RemoteSetting.iso] = iso;
        remote.callFailure = failure;
        await pumpScreen(tester);

        await tester.tap(chip('ISO 400'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ListTile, '100'));
        await tester.pumpAndSettle();

        expect(
          find.text(RemoteShootingScreen.settingFailedText(RemoteSetting.iso)),
          findsOneWidget,
        );
      });
    }

    testWidgets('while reconnecting the chips are off', (tester) async {
      remote.states[RemoteSetting.iso] = iso;
      await pumpScreen(tester);
      await pumpScreen(tester, attached: false);

      expect(find.text('ISO 400'), findsOneWidget);
      expect(tester.widget<ActionChip>(chip('ISO 400')).onPressed, isNull);
    });
  });

  testWidgets('a sideways thumbnail is turned upright', (tester) async {
    final jpeg = exifJpeg(orientation: 6);
    client
      ..thumbnailsUpright = false
      ..contentOverrides[2] = jpeg;
    remote.onFired = () =>
        client.objects.add(cameraObject(2, 'IMG_0002.JPG', size: jpeg.length));
    await pumpScreen(tester);

    await tester.tap(find.text(RemoteShootingScreen.shutterLabel));
    await pumpUntil(
      tester,
      () => tester
          .widgetList<RotatedBox>(
            find.ancestor(
              of: find.byType(Image),
              matching: find.byType(RotatedBox),
            ),
          )
          .any((box) => box.quarterTurns == 1),
    );
    expect(thumbnailCache.turnsOf(client.objects.last), 1);
  });
}
