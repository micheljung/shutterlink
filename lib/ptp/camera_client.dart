import 'dart:typed_data';

import 'package:equatable/equatable.dart';

import 'remote_control.dart';
import 'shutter_control.dart';

class CameraIdentity extends Equatable {
  const CameraIdentity({required this.guid, required this.name});

  final Uint8List guid;
  final String name;

  @override
  List<Object?> get props => [guid, name];
}

class CameraDeviceInfo extends Equatable {
  const CameraDeviceInfo({
    required this.manufacturer,
    required this.model,
    required this.deviceVersion,
    required this.serialNumber,
    required this.operationsSupported,
  });

  final String manufacturer;
  final String model;
  final String deviceVersion;
  final String serialNumber;
  final List<int> operationsSupported;

  @override
  List<Object?> get props => [
    manufacturer,
    model,
    deviceVersion,
    serialNumber,
    operationsSupported,
  ];
}

enum CameraObjectKind { jpeg, raw }

class CameraObject extends Equatable {
  const CameraObject({
    required this.handle,
    required this.storageId,
    required this.filename,
    required this.size,
    required this.captureDate,
    required this.kind,
  });

  final int handle;
  final int storageId;
  final String filename;
  final int size;
  final DateTime? captureDate;
  final CameraObjectKind kind;

  @override
  List<Object?> get props => [
    handle,
    storageId,
    filename,
    size,
    captureDate,
    kind,
  ];
}

class PairingRequiredException implements Exception {
  const PairingRequiredException([this.reason]);

  final int? reason;

  @override
  String toString() => 'PairingRequiredException(reason: $reason)';
}

class CameraBusyException implements Exception {
  const CameraBusyException([this.reason]);

  final int? reason;

  @override
  String toString() => 'CameraBusyException(reason: $reason)';
}

class CameraDisconnectedException implements Exception {
  const CameraDisconnectedException([this.cause]);

  final Object? cause;

  @override
  String toString() => 'CameraDisconnectedException($cause)';
}

/// The camera is on the cable but does not answer the reset sequence, as
/// when its firmware crashed.
class CameraNotRespondingException extends CameraDisconnectedException {
  const CameraNotRespondingException([super.cause]);

  @override
  String toString() => 'CameraNotRespondingException($cause)';
}

class PtpResponseException implements Exception {
  const PtpResponseException(this.operation, this.responseCode);

  final int operation;
  final int responseCode;

  @override
  String toString() =>
      'PtpResponseException(op: 0x${operation.toRadixString(16)}, '
      'code: 0x${responseCode.toRadixString(16)})';
}

class DeleteDeniedException implements Exception {
  const DeleteDeniedException(this.responseCode);

  final int responseCode;

  @override
  String toString() =>
      'DeleteDeniedException(code: 0x${responseCode.toRadixString(16)})';
}

class TransferCancelledException implements Exception {
  const TransferCancelledException();
}

class CancelToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;
}

typedef ChunkWriter = Future<void> Function(Uint8List chunk);
typedef TransferProgress = void Function(int received, int total);

/// How a transport that was dropped is retried: after [first], then every
/// [repeat].
class ReconnectPolicy {
  const ReconnectPolicy({required this.first, required this.repeat});

  final Duration first;
  final Duration repeat;
}

abstract interface class CameraClient {
  CameraDeviceInfo get deviceInfo;

  Future<void> get disconnected;

  Stream<int> get addedObjects;

  /// The card contents changed without the camera naming the object. The
  /// EOS R reports a new shot only this way.
  Stream<void> get storageChanged;

  Future<List<CameraObject>> listPhotos();

  /// Handles in the newest DCIM folder of every storage, where new shots land.
  Future<List<int>> newestFolderHandles();

  Future<CameraObject?> objectInfo(int handle);

  Future<DateTime?> cameraTime();

  /// An [urgent] read jumps the queue of background reads, such as the
  /// gallery's, and cannot be cancelled: passing a [cancelToken] with it
  /// throws an [ArgumentError].
  Future<Uint8List?> thumbnail(
    int handle, {
    CancelToken? cancelToken,
    bool urgent = false,
  });

  /// Whether [thumbnail] already shows a photo the right way up. A camera's
  /// thumbnail is stored as the sensor saw it, whichever way the camera was
  /// held.
  bool get thumbnailsUpright;

  /// Null keeps the supervisor's own backoff.
  ReconnectPolicy? get reconnectPolicy;

  /// Streams [object] from [offset] to [write]: [length] bytes, or to the
  /// end without one. [chunkSize] caps each transfer request; without it
  /// the transport picks its own.
  Future<void> download(
    CameraObject object,
    ChunkWriter write, {
    int offset = 0,
    int? length,
    TransferProgress? onProgress,
    CancelToken? cancelToken,
    int? chunkSize,
  });

  bool get canDelete;

  /// Removes the file from the card. A handle that is already gone counts as
  /// deleted.
  Future<void> delete(int handle);

  /// Fires the shutter over the cable, or null when the camera offers no
  /// remote capture.
  ShutterControl? get shutter;

  /// Remote shooting, or null when the camera offers none.
  RemoteControl? get remoteControl;

  Future<void> close();
}
