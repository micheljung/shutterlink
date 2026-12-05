import 'dart:typed_data';

import 'package:equatable/equatable.dart';

import '../dataset.dart';
import 'nikon_constants.dart';

const _recordSize = 6;

sealed class NikonCameraEvent extends Equatable {
  const NikonCameraEvent();

  @override
  List<Object?> get props => const [];
}

class NikonObjectAdded extends NikonCameraEvent {
  const NikonObjectAdded(this.handle);

  final int handle;

  @override
  List<Object?> get props => [handle];
}

class NikonObjectRemoved extends NikonCameraEvent {
  const NikonObjectRemoved(this.handle);

  final int handle;

  @override
  List<Object?> get props => [handle];
}

class NikonStorageChanged extends NikonCameraEvent {
  const NikonStorageChanged();
}

/// Parses a Nikon GetEvent response: a u16 count, then that many records of a
/// u16 event code and a u32 parameter. Events other than the ones the app
/// follows are dropped. The camera forgets events once it has sent them, so a
/// response cut short keeps the records that arrived whole.
List<NikonCameraEvent> parseNikonEvents(Uint8List data) {
  if (data.length < 2) {
    return const [];
  }
  final reader = PtpDataReader(data);
  final count = reader.u16();
  final events = <NikonCameraEvent>[];
  for (var i = 0; i < count && reader.remaining >= _recordSize; i++) {
    final code = reader.u16();
    final parameter = reader.u32();
    final event = switch (code) {
      NikonEvent.objectAdded => NikonObjectAdded(parameter),
      NikonEvent.objectRemoved => NikonObjectRemoved(parameter),
      NikonEvent.storeAdded ||
      NikonEvent.storeRemoved ||
      NikonEvent.storageInfoChanged => const NikonStorageChanged(),
      _ => null,
    };
    if (event != null) {
      events.add(event);
    }
  }
  return events;
}
