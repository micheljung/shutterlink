import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shutterlink/data/settings_repository.dart';
import 'package:shutterlink/feature/connect/connect_cubit.dart';
import 'package:shutterlink/feature/connect/connect_state.dart';
import 'package:shutterlink/feature/live_view_probe/live_view_probe_screen.dart';
import 'package:shutterlink/feature/mode/mode_cubit.dart';
import 'package:shutterlink/feature/mode/mode_picker_screen.dart';
import 'package:shutterlink/feature/mode/operating_mode.dart';
import 'package:shutterlink/feature/sessions/sessions_upload_cubit.dart';
import 'package:shutterlink/feature/settings/settings_cubit.dart';
import 'package:shutterlink/feature/settings/upload_settings_cubit.dart';
import 'package:shutterlink/feature/upload/upload_status_cubit.dart';
import 'package:shutterlink/feature/upload/upload_status_indicator.dart';
import 'package:shutterlink/ptpip/camera_client.dart';
import 'package:shutterlink/upload/destination.dart';

import '../../fakes/fake_camera_client.dart';
import '../../fakes/fake_remote_control.dart';

class _MockConnectCubit extends MockCubit<ConnectState>
    implements ConnectCubit {}

class _MockSettingsCubit extends MockCubit<SettingsState>
    implements SettingsCubit {}

class _MockUploadSettingsCubit extends MockCubit<UploadSettingsState>
    implements UploadSettingsCubit {}

class _MockUploadStatusCubit extends MockCubit<UploadStatusState>
    implements UploadStatusCubit {}

class _MockSessionsUploadCubit extends MockCubit<SessionsUploadState>
    implements SessionsUploadCubit {}

const _destination = Destination(
  type: DestinationType.webdav,
  endpoint: 'https://dav.example.com',
);
const _phoneSize = Size(390, 844);
const _mediumSize = Size(600, 1000);
const _scrollStep = 100.0;

void main() {
  late _MockConnectCubit connect;
  late ModeCubit modes;

  setUp(() {
    connect = _MockConnectCubit();
    modes = ModeCubit();
    addTearDown(modes.close);
    when(() => connect.state)
        .thenReturn(ConnectConnected(FakeCameraClient([])));
    when(() => connect.disconnect()).thenAnswer((_) async {});
  });

  CameraClient remoteCamera() =>
      FakeCameraClient([])..remoteControl = FakeRemoteControl();

  Future<void> pumpPicker(WidgetTester tester, {CameraClient? client}) async {
    final settings = _MockSettingsCubit();
    when(() => settings.state).thenReturn(
      const SettingsState(
        format: DownloadFormat.jpeg,
        sessionsConfigured: true,
      ),
    );
    final uploadSettings = _MockUploadSettingsCubit();
    when(() => uploadSettings.state)
        .thenReturn(const UploadSettingsState(destination: _destination));
    final uploads = _MockUploadStatusCubit();
    when(() => uploads.state).thenReturn(const UploadStatusState());
    final sessions = _MockSessionsUploadCubit();
    when(() => sessions.state).thenReturn(const SessionsUploadState());
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<ConnectCubit>.value(value: connect),
          BlocProvider<ModeCubit>.value(value: modes),
          BlocProvider<SettingsCubit>.value(value: settings),
          BlocProvider<UploadSettingsCubit>.value(value: uploadSettings),
          BlocProvider<UploadStatusCubit>.value(value: uploads),
          BlocProvider<SessionsUploadCubit>.value(value: sessions),
        ],
        child: MaterialApp(home: ModePickerScreen(client: client)),
      ),
    );
  }

  testWidgets('shows the title and every mode with its description', (
    tester,
  ) async {
    await pumpPicker(tester, client: remoteCamera());

    expect(find.text(ModePickerScreen.title), findsOneWidget);
    for (final mode in OperatingMode.values) {
      expect(find.text(mode.label), findsOneWidget);
      expect(find.text(mode.description), findsOneWidget);
    }
  });

  for (final mode in OperatingMode.values) {
    testWidgets('tapping ${mode.label} enters it', (tester) async {
      await pumpPicker(tester, client: remoteCamera());

      await tester.tap(find.text(mode.label));
      await tester.pumpAndSettle();

      expect(modes.state, mode);
    });
  }

  testWidgets('on a phone every mode is reachable by scrolling', (
    tester,
  ) async {
    tester.view
      ..physicalSize = _phoneSize
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpPicker(tester, client: remoteCamera());

    final mode = OperatingMode.values.last;
    await tester.scrollUntilVisible(find.text(mode.description), _scrollStep);
    // The scroll ends with ensureVisible, which lays out on the next frame.
    await tester.pump();
    await tester.tap(find.text(mode.label));
    await tester.pumpAndSettle();

    expect(modes.state, mode);
  });

  testWidgets('Remote shows only for a camera with a remote control', (
    tester,
  ) async {
    await pumpPicker(tester, client: FakeCameraClient([]));
    expect(find.text(OperatingMode.remoteShooting.label), findsNothing);
    expect(find.text(OperatingMode.browse.label), findsOneWidget);
    expect(find.text(OperatingMode.liveShare.label), findsOneWidget);

    await pumpPicker(tester);
    expect(find.text(OperatingMode.remoteShooting.label), findsNothing);

    await pumpPicker(tester, client: remoteCamera());
    expect(find.text(OperatingMode.remoteShooting.label), findsOneWidget);
  });

  testWidgets('at 600 px four cards sit in a 2 x 2 grid', (tester) async {
    tester.view
      ..physicalSize = _mediumSize
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpPicker(tester, client: remoteCamera());

    Rect card(OperatingMode mode) => tester.getRect(
      find.ancestor(of: find.text(mode.label), matching: find.byType(Card)),
    );
    final browse = card(OperatingMode.browse);
    final upload = card(OperatingMode.autoUpload);
    final share = card(OperatingMode.liveShare);
    final remote = card(OperatingMode.remoteShooting);

    expect(upload.top, browse.top);
    expect(upload.left, greaterThan(browse.right));
    expect(share.top, greaterThan(browse.bottom));
    expect(share.left, browse.left);
    expect(remote.top, share.top);
    expect(remote.left, upload.left);
    expect(browse.width, upload.width);
    expect(browse.width, greaterThan(_mediumSize.width / 3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('at 600 px three cards sit in one row', (tester) async {
    tester.view
      ..physicalSize = _mediumSize
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpPicker(tester, client: FakeCameraClient([]));

    final tops = {
      for (final mode in ModePickerScreen.modesFor(null))
        tester
            .getRect(
              find.ancestor(
                of: find.text(mode.label),
                matching: find.byType(Card),
              ),
            )
            .top,
    };
    expect(tops, hasLength(1));
  });

  testWidgets('has the upload indicator, Settings and Disconnect', (
    tester,
  ) async {
    await pumpPicker(tester);

    expect(find.byTooltip(UploadStatusIndicator.tooltip), findsOneWidget);
    expect(find.byTooltip('Settings'), findsOneWidget);
    await tester.tap(find.byTooltip('Disconnect'));
    verify(() => connect.disconnect()).called(1);
  });

  testWidgets('says how the camera is connected', (tester) async {
    when(() => connect.state).thenReturn(
      ConnectConnected(FakeCameraClient([]), target: const DemoTarget()),
    );
    await pumpPicker(tester);

    expect(
      find.text(ModePickerScreen.statusText(const DemoTarget())),
      findsOneWidget,
    );
  });

  testWidgets('the live view probe opens from the app bar', (tester) async {
    await pumpPicker(tester);

    await tester.tap(find.byTooltip(LiveViewProbe.title));
    await tester.pumpAndSettle();

    expect(find.text(LiveViewProbe.notCanonText), findsOneWidget);
  });

  testWidgets('a release build hides the live view probe', (tester) async {
    ModePickerScreen.hidesDebugTools = true;
    addTearDown(() => ModePickerScreen.hidesDebugTools = false);
    await pumpPicker(tester);

    expect(find.byTooltip(LiveViewProbe.title), findsNothing);
    expect(find.byTooltip('Settings'), findsOneWidget);
  });
}
