import 'dart:math';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:shutterlink/ptp/canon/canon_constants.dart';
import 'package:shutterlink/ptp/canon/canon_events.dart';
import 'package:shutterlink/ptp/dataset.dart';
import 'package:shutterlink/ptp/nikon/nikon_constants.dart';
import 'package:shutterlink/ptp/ptp_constants.dart';

const fakeStorageId = 0x00020001;
const _canonVendorExtensionId = 0x0B;
const _recordTypeAt = 0x04;
const _recordHandleAt = 0x08;
const _addedStorageAt = 0x0C;
const _addedFormatAt = 0x10;
const _addedSizeAt = 0x1C;
const _addedParentAt = 0x20;
const _objectAddedNameOffset = 0x28;
const _added64ParentAt = 0x24;
const _objectAdded64NameOffset = 0x2C;
const _transferFormatAt = 0x0C;
const _transferSizeAt = 0x14;
const _transferNameOffset = 0x1C;

class FakeObject {
  FakeObject({
    required this.handle,
    required this.format,
    required this.filename,
    this.parent = 0,
    this.storageId = fakeStorageId,
    this.captureDate = '',
    Uint8List? content,
    this.thumbnail,
  }) : content = content ?? Uint8List(0);

  final int handle;
  final int format;
  final String filename;
  final int parent;
  final int storageId;
  final String captureDate;
  final Uint8List content;
  final Uint8List? thumbnail;

  PtpObjectInfo get info => PtpObjectInfo(
    storageId: storageId,
    objectFormat: format,
    compressedSize: content.length,
    parentObject: parent,
    filename: filename,
    captureDate: captureDate,
  );
}

Uint8List _withName(ByteData record, int nameOffset, String name) {
  final bytes = record.buffer.asUint8List();
  bytes.setAll(nameOffset, name.codeUnits);
  return bytes;
}

ByteData _record(int type, int nameOffset, String name) {
  final size = nameOffset + name.length + 1;
  return ByteData(size)
    ..setUint32(0, size, Endian.little)
    ..setUint32(_recordTypeAt, type, Endian.little);
}

/// A Canon ObjectAddedEx (or ObjectAddedEx64) record, laid out like
/// libgphoto2's `ptp_unpack_CANON_changes` reads it.
Uint8List objectAddedRecord(FakeObject object, {bool sixtyFourBit = false}) {
  final nameOffset = sixtyFourBit
      ? _objectAdded64NameOffset
      : _objectAddedNameOffset;
  final record =
      _record(
          sixtyFourBit
              ? CanonEosEvent.objectAddedEx64
              : CanonEosEvent.objectAddedEx,
          nameOffset,
          object.filename,
        )
        ..setUint32(_recordHandleAt, object.handle, Endian.little)
        ..setUint32(_addedStorageAt, object.storageId, Endian.little)
        ..setUint16(_addedFormatAt, object.format, Endian.little);
  if (sixtyFourBit) {
    record
      ..setUint64(_addedSizeAt, object.content.length, Endian.little)
      ..setUint32(_added64ParentAt, object.parent, Endian.little);
  } else {
    record
      ..setUint32(_addedSizeAt, object.content.length, Endian.little)
      ..setUint32(_addedParentAt, object.parent, Endian.little);
  }
  return _withName(record, nameOffset, object.filename);
}

Uint8List transferRequestRecord(FakeObject object) {
  final record =
      _record(
          CanonEosEvent.requestObjectTransfer,
          _transferNameOffset,
          object.filename,
        )
        ..setUint32(_recordHandleAt, object.handle, Endian.little)
        ..setUint16(_transferFormatAt, object.format, Endian.little)
        ..setUint32(_transferSizeAt, object.content.length, Endian.little);
  return _withName(record, _transferNameOffset, object.filename);
}

Uint8List objectRemovedRecord(int handle) {
  const size = _recordHandleAt + 4;
  final record = ByteData(size)
    ..setUint32(0, size, Endian.little)
    ..setUint32(_recordTypeAt, CanonEosEvent.objectRemoved, Endian.little)
    ..setUint32(_recordHandleAt, handle, Endian.little);
  return record.buffer.asUint8List();
}

/// A Canon PropValueChanged record with a single u32 value.
Uint8List propertyChangedRecord(int property, int value) {
  const size = _recordHandleAt + 8;
  final record = ByteData(size)
    ..setUint32(0, size, Endian.little)
    ..setUint32(_recordTypeAt, CanonEosEvent.propValueChanged, Endian.little)
    ..setUint32(_recordHandleAt, property, Endian.little)
    ..setUint32(_recordHandleAt + 4, value, Endian.little);
  return record.buffer.asUint8List();
}

/// A Canon StorageInfoChanged record, as the EOS R sends it per shot.
Uint8List storageChangedRecord(int storageId) {
  const size = _recordHandleAt + 4;
  final record = ByteData(size)
    ..setUint32(0, size, Endian.little)
    ..setUint32(_recordTypeAt, CanonEosEvent.storageInfoChanged, Endian.little)
    ..setUint32(_recordHandleAt, storageId, Endian.little);
  return record.buffer.asUint8List();
}

Uint8List patternBytes(int length, {int seed = 1}) {
  final random = Random(seed);
  return Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));
}

Uint8List ptpStringValue(String value) =>
    (PtpDataWriter()..string(value)).toBytes();

/// The camera's answer to one command.
class FakePtpReply {
  const FakePtpReply(
    this.code, {
    this.params = const [],
    this.data,
    this.dropAfterBytes,
  });

  final int code;
  final List<int> params;
  final Uint8List? data;

  /// Cut the link after this many bytes of [data] instead of answering.
  final int? dropAfterBytes;
}

/// A PTP camera with an EOS's opcodes and card, independent of the wire.
/// Each transport adapter records a command in [receivedOpcodes] when it
/// arrives and asks [handle] for the reply when it is due.
class FakePtpDevice {
  FakePtpDevice({
    List<FakeObject>? objects,
    this.dropAfterPartialBytes,
    this.supportedOperations = defaultOperations,
    this.openSessionCode = PtpResponseCode.ok,
    this.eventRecords,
    this.initialDump,
    this.eventDataOverride,
    Map<int, Uint8List>? devicePropertyValues,
    this.devicePropValueCode = PtpResponseCode.ok,
    this.deleteDeniedCode,
    this.deleteBusyResponses = 0,
    this._deviceInfo,
  }) : objects = objects ?? defaultObjects(),
       devicePropertyValues = devicePropertyValues ?? {};

  static const defaultOperations = [
    PtpOperation.getDeviceInfo,
    PtpOperation.openSession,
    PtpOperation.closeSession,
    PtpOperation.getStorageIds,
    PtpOperation.getObjectHandles,
    PtpOperation.getObjectInfo,
    PtpOperation.getThumb,
    PtpOperation.deleteObject,
    PtpOperation.getPartialObject,
    PtpOperation.getDevicePropValue,
    CanonEosOperation.setRemoteMode,
    CanonEosOperation.setEventMode,
    CanonEosOperation.getEvent,
  ];

  static const dcimHandle = 0x10;
  static const folderHandle = 0x11;
  static const jpegHandle = 0x21;
  static const rawHandle = 0x22;
  static const videoHandle = 0x23;
  static const largeJpegHandle = 0x24;
  static const rootJpegHandle = 0x25;
  static const jpegSize = 3000;
  static const rawSize = 5000;
  static const largeSize = 2 * 1024 * 1024 + 12345;

  static final _largeContent = patternBytes(largeSize, seed: largeJpegHandle);

  static List<FakeObject> defaultObjects() => [
    FakeObject(
      handle: dcimHandle,
      format: PtpObjectFormat.association,
      filename: 'DCIM',
    ),
    FakeObject(
      handle: folderHandle,
      format: PtpObjectFormat.association,
      filename: '100CANON',
      parent: dcimHandle,
    ),
    FakeObject(
      handle: jpegHandle,
      format: PtpObjectFormat.exifJpeg,
      filename: 'IMG_0001.JPG',
      parent: folderHandle,
      captureDate: '20240102T030405',
      content: patternBytes(jpegSize, seed: jpegHandle),
      thumbnail: patternBytes(100, seed: 99),
    ),
    FakeObject(
      handle: rawHandle,
      format: CanonObjectFormat.cr3,
      filename: 'IMG_0001.CR3',
      parent: folderHandle,
      captureDate: '20240102T030405',
      content: patternBytes(rawSize, seed: rawHandle),
    ),
    FakeObject(
      handle: videoHandle,
      format: CanonObjectFormat.mov,
      filename: 'MVI_0002.MOV',
      parent: folderHandle,
      content: patternBytes(10, seed: videoHandle),
    ),
    FakeObject(
      handle: largeJpegHandle,
      format: PtpObjectFormat.exifJpeg,
      filename: 'IMG_0003.JPG',
      parent: folderHandle,
      captureDate: '20240105T101010.5',
      content: _largeContent,
    ),
    FakeObject(
      handle: rootJpegHandle,
      format: PtpObjectFormat.jfif,
      filename: 'ROOT.JPG',
      content: patternBytes(10, seed: rootJpegHandle),
    ),
  ];

  final List<FakeObject> objects;
  final Map<int, Uint8List> devicePropertyValues;
  final int devicePropValueCode;
  int? deleteDeniedCode;
  int deleteBusyResponses;
  int? dropAfterPartialBytes;
  final List<int> supportedOperations;
  final int openSessionCode;
  final Uint8List? eventRecords;
  final Uint8List? initialDump;
  Uint8List? eventDataOverride;
  final _pendingEvents = <Uint8List>[];

  /// Nikon GetEvent answers, one per poll; an empty event list when drained.
  final nikonEventQueue = <Uint8List>[];
  int getEventCount = 0;

  /// InitiateCapture answers DeviceBusy this many times before accepting.
  int initiateCaptureBusyResponses = 0;

  /// Answers every shutter operation with this code instead of OK.
  int? shutterFailureCode;

  /// How many RemoteReleaseOff commands fail before one succeeds.
  int remoteReleaseOffFailures = 0;

  /// RemoteReleaseOn answers DeviceBusy this many times before accepting.
  int remoteReleaseOnBusyResponses = 0;
  final receivedOpcodes = <int>[];
  int _partialBytesSent = 0;

  void addObject(FakeObject object, {bool sixtyFourBit = false}) {
    objects.add(object);
    queueEventRecord(objectAddedRecord(object, sixtyFourBit: sixtyFourBit));
  }

  void removeObject(int handle) {
    objects.removeWhere((object) => object.handle == handle);
    queueEventRecord(objectRemovedRecord(handle));
  }

  void queueEventRecord(Uint8List record) => _pendingEvents.add(record);

  FakePtpReply handle(int opcode, List<int> params) {
    final p = params;
    FakeObject? object(int handle) =>
        objects.firstWhereOrNull((o) => o.handle == handle);
    switch (opcode) {
      case PtpOperation.openSession:
        return FakePtpReply(openSessionCode);
      case PtpOperation.getDeviceInfo:
        return FakePtpReply(PtpResponseCode.ok, data: deviceInfo.encode());
      case PtpOperation.getStorageIds:
        return FakePtpReply(
          PtpResponseCode.ok,
          data: _u32Array([fakeStorageId]),
        );
      case PtpOperation.getObjectHandles:
        final parent = p[2];
        final handles = objects
            .where(
              (o) => switch (parent) {
                PtpHandle.root => o.parent == 0,
                0 => true,
                _ => o.parent == parent,
              },
            )
            .map((o) => o.handle)
            .toList();
        return FakePtpReply(PtpResponseCode.ok, data: _u32Array(handles));
      case PtpOperation.getObjectInfo:
        final o = object(p[0]);
        return o == null
            ? const FakePtpReply(PtpResponseCode.invalidObjectHandle)
            : FakePtpReply(PtpResponseCode.ok, data: o.info.encode());
      case PtpOperation.getThumb:
        final thumb = object(p[0])?.thumbnail;
        return thumb == null
            ? const FakePtpReply(PtpResponseCode.noThumbnailPresent)
            : FakePtpReply(PtpResponseCode.ok, data: thumb);
      case PtpOperation.deleteObject:
        final o = object(p[0]);
        final denied = deleteDeniedCode;
        if (o == null) {
          return const FakePtpReply(PtpResponseCode.invalidObjectHandle);
        } else if (deleteBusyResponses > 0) {
          deleteBusyResponses--;
          return const FakePtpReply(PtpResponseCode.deviceBusy);
        } else if (denied != null) {
          return FakePtpReply(denied);
        }
        objects.remove(o);
        return const FakePtpReply(PtpResponseCode.ok);
      case PtpOperation.getPartialObject:
        final o = object(p[0]);
        if (o == null) {
          return const FakePtpReply(PtpResponseCode.invalidObjectHandle);
        }
        final start = min(p[1], o.content.length);
        final end = min(start + p[2], o.content.length);
        final data = Uint8List.sublistView(o.content, start, end);
        final drop = dropAfterPartialBytes;
        if (drop != null && _partialBytesSent + end - start > drop) {
          return FakePtpReply(
            PtpResponseCode.ok,
            data: data,
            dropAfterBytes: 0,
          );
        }
        _partialBytesSent += end - start;
        return FakePtpReply(PtpResponseCode.ok, data: data);
      case PtpOperation.getDevicePropValue:
        final value = devicePropertyValues[p[0]];
        if (value == null) {
          return const FakePtpReply(PtpResponseCode.devicePropNotSupported);
        } else if (devicePropValueCode != PtpResponseCode.ok) {
          return FakePtpReply(devicePropValueCode);
        }
        return FakePtpReply(PtpResponseCode.ok, data: value);
      case CanonEosOperation.getEvent:
        return FakePtpReply(PtpResponseCode.ok, data: _eventData());
      case NikonOperation.getEvent:
        return FakePtpReply(
          PtpResponseCode.ok,
          data: nikonEventQueue.isEmpty
              ? Uint8List(2)
              : nikonEventQueue.removeAt(0),
        );
      case PtpOperation.initiateCapture:
        if (initiateCaptureBusyResponses > 0) {
          initiateCaptureBusyResponses--;
          return const FakePtpReply(PtpResponseCode.deviceBusy);
        }
        return FakePtpReply(shutterFailureCode ?? PtpResponseCode.ok);
      case CanonEosOperation.remoteReleaseOn
          when remoteReleaseOnBusyResponses > 0:
        remoteReleaseOnBusyResponses--;
        return const FakePtpReply(PtpResponseCode.deviceBusy);
      case CanonEosOperation.remoteReleaseOff when remoteReleaseOffFailures > 0:
        remoteReleaseOffFailures--;
        return const FakePtpReply(PtpResponseCode.generalError);
      case CanonEosOperation.remoteReleaseOn ||
          CanonEosOperation.remoteReleaseOff ||
          CanonEosOperation.bulbStart ||
          CanonEosOperation.bulbEnd:
        return FakePtpReply(shutterFailureCode ?? PtpResponseCode.ok);
      case PtpOperation.closeSession ||
          CanonEosOperation.setRemoteMode ||
          CanonEosOperation.setEventMode:
        return const FakePtpReply(PtpResponseCode.ok);
      default:
        return const FakePtpReply(PtpResponseCode.operationNotSupported);
    }
  }

  Uint8List _eventData() {
    final first = getEventCount++ == 0;
    final override = eventDataOverride;
    if (override != null) {
      return override;
    }
    final events = PtpDataWriter();
    final dump = initialDump;
    if (first && dump != null) {
      events.bytes(dump);
    }
    final records = eventRecords;
    if (records != null) {
      events.bytes(records);
    }
    _pendingEvents
      ..forEach(events.bytes)
      ..clear();
    events
      ..u32(canonEventHeaderSize)
      ..u32(CanonEosEvent.terminator);
    return events.toBytes();
  }

  final PtpDeviceInfo? _deviceInfo;

  /// An EOS R unless the test passes another camera.
  PtpDeviceInfo get deviceInfo => _deviceInfo ?? _eosDeviceInfo;

  PtpDeviceInfo get _eosDeviceInfo => PtpDeviceInfo(
    standardVersion: 100,
    vendorExtensionId: _canonVendorExtensionId,
    vendorExtensionVersion: 100,
    vendorExtensionDesc: 'microsoft.com: 1.0',
    functionalMode: 0,
    operationsSupported: supportedOperations,
    eventsSupported: const [],
    devicePropertiesSupported: devicePropertyValues.keys.toList(),
    captureFormats: const [],
    imageFormats: const [PtpObjectFormat.exifJpeg, CanonObjectFormat.cr3],
    manufacturer: 'Canon Inc.',
    model: 'Canon EOS R',
    deviceVersion: '1-1.8.0',
    serialNumber: '123456789',
  );

  static Uint8List _u32Array(List<int> values) =>
      (PtpDataWriter()..u32Array(values)).toBytes();
}
