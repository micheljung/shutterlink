import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shutterlink/app.dart';
import 'package:shutterlink/data/camera_host_resolver.dart';
import 'package:shutterlink/data/destination_repository.dart';
import 'package:shutterlink/data/download_history.dart';
import 'package:shutterlink/data/identity_repository.dart';
import 'package:shutterlink/data/intervalometer_repository.dart';
import 'package:shutterlink/data/live_service.dart';
import 'package:shutterlink/data/network_binder.dart';
import 'package:shutterlink/data/session_repository.dart';
import 'package:shutterlink/data/session_seen_store.dart';
import 'package:shutterlink/data/sessions_credentials.dart';
import 'package:shutterlink/data/sessions_upload_queue.dart';
import 'package:shutterlink/data/settings_repository.dart';
import 'package:shutterlink/data/upload_transport.dart';
import 'package:shutterlink/feature/connect/connect_cubit.dart';
import 'package:shutterlink/feature/connect/connect_screen.dart';
import 'package:shutterlink/feature/gallery/thumbnail_cache.dart';
import 'package:shutterlink/feature/intervalometer/intervalometer_cubit.dart';
import 'package:shutterlink/feature/live/ingest_coordinator.dart';
import 'package:shutterlink/feature/mode/operating_mode.dart';
import 'package:shutterlink/feature/sessions/session_code.dart';
import 'package:shutterlink/feature/sessions/sessions_dependencies.dart';
import 'package:shutterlink/remote/demo_remote.dart';
import 'package:shutterlink/remote/remote_bluetooth.dart';
import 'package:shutterlink/upload/backend_factory.dart';
import 'package:shutterlink/upload/destination.dart';
import 'package:shutterlink/upload/media_saver.dart';
import 'package:shutterlink/upload/network_policy.dart';
import 'package:shutterlink/upload/tcp_connector.dart';
import 'package:shutterlink/upload/upload_queue.dart';
import 'package:shutterlink/usb/usb_camera_platform.dart';

import 'fake_camera_client.dart';
import 'fake_sessions_credentials.dart';

class NoopNetworkBinder implements NetworkBinder {
  @override
  Future<String?> acquireBinding(
    String owner, {
    bool holdNetwork = false,
  }) async => null;

  @override
  Future<void> releaseBinding(String owner) async {}

  @override
  void transferBinding(String from, String to) {}

  @override
  Stream<void> get bindingLost => const Stream.empty();

  @override
  Future<void> acquireMulticastLock() async {}

  @override
  Future<void> releaseMulticastLock() async {}
}

/// The upload half of [AppDependencies]. The queue is not started, so it
/// reports an empty snapshot and touches no files.
({
  DestinationRepository destinations,
  UploadQueue uploadQueue,
  IngestCoordinator ingestCoordinator,
  LiveService liveService,
})
testUploadDependencies(SharedPreferences prefs, Directory root) {
  FlutterSecureStorage.setMockInitialValues({});
  final destinations = DestinationRepository(prefs);
  return (
    destinations: destinations,
    uploadQueue: UploadQueue(
      repository: UploadQueueRepository.inDirectory(root),
      stagingDirectory: Directory(
        p.join(root.path, UploadQueue.stagingDirectoryName),
      ),
      mediaSaver: PhotoSaverMediaSaver(RecordingPhotoSaver()),
      backendFactory: destinationBackendFactory(destinations.readSecrets),
      destination: destinations.destination,
    ),
    ingestCoordinator: IngestCoordinator(),
    liveService: PlatformLiveService(isAndroid: false),
  );
}

bool _claimsNone(int vendorId) => false;

Future<void> noConnectionTest(
  Destination destination,
  DestinationSecrets secrets,
) async {}

typedef SessionsDependenciesFactory = SessionsDependencies Function(
  SettingsRepository settings,
  Directory directory,
  IngestCoordinator coordinator,
);

/// A transport that is always available and answers with [newClient].
TunnelTransport testTransport(http.Client Function() newClient) =>
    TunnelTransport(
      ValueNotifier(const NetworkStatus.unrestricted()),
      connector: directNetworkConnector,
      newClient: newClient,
    );

SessionsDependencies testSessionsDependencies(
  SettingsRepository settings,
  Directory directory,
  IngestCoordinator coordinator, {
  SessionsCredentials? credentials,
  http.Client Function()? newClient,
  SessionCodeGenerator? codes,
}) => SessionsDependencies(
  repository: SessionRepository(
    File(p.join(directory.path, SessionRepository.fileName)),
    codes: codes,
  ),
  seen: SessionSeenStore(
    File(p.join(directory.path, SessionSeenStore.fileName)),
  ),
  queue: SessionsUploadQueue(
    File(p.join(directory.path, SessionsUploadQueue.fileName)),
  ),
  credentials: credentials ?? FakeSessionsCredentials(),
  transport: testTransport(
    newClient ??
        () => MockClient((_) async => http.Response('', HttpStatus.notFound)),
  ),
  settings: settings,
  uploadDirectory: Directory(
    p.join(directory.path, SessionsDependencies.uploadDirectoryName),
  ),
  ingestCoordinator: coordinator,
);

/// Taps Connect on the connect screen, then picks Browse & Download.
Future<void> connectAndBrowse(WidgetTester tester) async {
  await tester.tap(find.text(ConnectScreen.connectLabel));
  await tester.pumpAndSettle();
  await tester.tap(find.text(OperatingMode.browse.label));
  await tester.pumpAndSettle();
}

Future<AppDependencies> testDependencies(
  CameraConnector connector, {
  Map<String, Object> prefs = const {},
  SessionsDependenciesFactory sessions = testSessionsDependencies,
  UsbCameraPlatform usb = const NoUsbCameraPlatform(),
  UsbVendorClaim claimsUsbVendor = _claimsNone,
  ThumbnailCache? thumbnailCache,
  RemoteBluetooth remoteBluetooth = const DemoRemoteBluetooth(),
}) async {
  SharedPreferences.setMockInitialValues({
    SettingsRepository.onboardingSeenKey: true,
    ...prefs,
  });
  final preferences = await SharedPreferences.getInstance();
  final settings = SettingsRepository(preferences);
  final historyDirectory = Directory.systemTemp.createTempSync(
    'shutterlink_test_history',
  );
  addTearDown(() => historyDirectory.deleteSync(recursive: true));
  final downloadDirectory = Directory.systemTemp.createTempSync(
    'shutterlink_test_downloads',
  );
  addTearDown(() {
    if (downloadDirectory.existsSync()) {
      downloadDirectory.deleteSync(recursive: true);
    }
  });
  final upload = testUploadDependencies(preferences, historyDirectory);
  return AppDependencies(
    claimsUsbVendor: claimsUsbVendor,
    settings: settings,
    identity: IdentityRepository(preferences),
    hostResolver: CameraHostResolver(settings, wifiGateway: () async => null),
    networkBinder: NoopNetworkBinder(),
    photoSaver: RecordingPhotoSaver(),
    connector: connector,
    thumbnailCache: thumbnailCache ?? MemoryThumbnailCache(),
    downloadDirectory: downloadDirectory,
    downloadHistory: DownloadHistoryRepository(
      File(p.join(historyDirectory.path, DownloadHistoryRepository.fileName)),
    ),
    destinations: upload.destinations,
    uploadQueue: upload.uploadQueue,
    ingestCoordinator: upload.ingestCoordinator,
    liveService: upload.liveService,
    connectionTester: noConnectionTest,
    sessions: sessions(settings, historyDirectory, upload.ingestCoordinator),
    usb: usb,
    intervalometer: IntervalometerRepository(preferences),
    remoteBluetooth: remoteBluetooth,
  );
}

IntervalometerCubit intervalometerCubitFor(AppDependencies dependencies) =>
    IntervalometerCubit(
      repository: dependencies.intervalometer,
      bluetooth: dependencies.remoteBluetooth,
      service: dependencies.liveService,
    );

/// An intervalometer with nothing paired, for screens tested on their own.
Future<IntervalometerCubit> idleIntervalometerCubit() async =>
    IntervalometerCubit(
      repository: IntervalometerRepository(
        await SharedPreferences.getInstance(),
      ),
      bluetooth: const DemoRemoteBluetooth(),
      service: PlatformLiveService(isAndroid: false, isIOS: false),
    );
