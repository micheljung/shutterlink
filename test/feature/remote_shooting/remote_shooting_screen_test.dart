import 'dart:async';
import 'dart:io';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:shutterlink/data/download_history.dart';
import 'package:shutterlink/data/settings_repository.dart';
import 'package:shutterlink/feature/download/download_cubit.dart';
import 'package:shutterlink/feature/download/download_state.dart';
import 'package:shutterlink/feature/gallery/photo_group.dart';
import 'package:shutterlink/feature/history/download_history_cubit.dart';
import 'package:shutterlink/feature/mode/attached_client.dart';
import 'package:shutterlink/feature/mode/mode_cubit.dart';
import 'package:shutterlink/feature/remote_shooting/remote_shooting_cubit.dart';
import 'package:shutterlink/feature/remote_shooting/remote_shooting_screen.dart';
import 'package:shutterlink/feature/sessions/sessions_upload_cubit.dart';
import 'package:shutterlink/feature/settings/settings_cubit.dart';
import 'package:shutterlink/feature/settings/upload_settings_cubit.dart';
import 'package:shutterlink/feature/upload/upload_status_cubit.dart';
import 'package:shutterlink/ptp/remote_control.dart';
import 'package:shutterlink/ptpip/camera_client.dart';

import '../../fakes/fake_camera_client.dart';
import '../../fakes/fake_remote_control.dart';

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

  setUp(() async {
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

  Future<void> pumpScreen(WidgetTester tester, {bool attached = true}) async {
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
            client: attached ? client : null,
            child: RemoteShootingScreen(client: client),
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
    expect(find.bySemanticsLabel('IMG_0002'), findsOneWidget);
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
}
