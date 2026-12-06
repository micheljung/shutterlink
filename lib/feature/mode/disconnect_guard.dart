import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../connect/connect_cubit.dart';
import '../intervalometer/intervalometer_cubit.dart';

/// The Disconnect buttons' action: asks first while a time-lapse fires the
/// camera over the same USB connection.
abstract final class DisconnectGuard {
  static const text =
      'A USB time-lapse is running. Disconnecting stops the camera link.';
  static const cancelLabel = 'Cancel';
  static const disconnectLabel = 'Disconnect';

  static Future<void> disconnect(BuildContext context) async {
    final connect = context.read<ConnectCubit>();
    final run = context.read<IntervalometerCubit?>()?.state;
    if (run != null && run.running && run.usb) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          content: const Text(text),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text(cancelLabel),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text(disconnectLabel),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    await connect.disconnect();
  }
}
