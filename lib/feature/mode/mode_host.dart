import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../ptpip/camera_client.dart';
import '../auto_upload/auto_upload_screen.dart';
import '../connect/connect_cubit.dart';
import '../connect/connect_state.dart';
import '../download/download_cubit.dart';
import '../download/download_state.dart';
import '../gallery/gallery_screen.dart';
import '../live_share/live_share_screen.dart';
import '../remote_shooting/remote_shooting_screen.dart';
import 'attached_client.dart';
import 'mode_cubit.dart';
import 'mode_picker_screen.dart';
import 'operating_mode.dart';
import 'reconnecting_overlay.dart';

/// Shows the picker or the active mode for the connected camera. While the
/// camera reconnects, the mode stays mounted under an overlay but makes no
/// calls on the dead client; the next client is attached to it.
class ModeHost extends StatefulWidget {
  const ModeHost({super.key});

  @override
  State<ModeHost> createState() => _ModeHostState();
}

class _ModeHostState extends State<ModeHost> {
  /// The last client that connected; dead while reconnecting.
  CameraClient? _client;

  /// The new client a download still running on the dead one resumes on,
  /// once it notices the drop and pauses.
  CameraClient? _resumeOn;

  /// Asked in turn, newest first, before back leaves the mode.
  final _backHandlers = <bool Function()>[];

  @override
  Widget build(BuildContext context) {
    final connection = context.watch<ConnectCubit>().state;
    final mode = context.watch<ModeCubit>().state;
    if (connection case ConnectConnected(:final client)) _client = client;
    final client = _client;
    final reconnecting = connection is ConnectReconnecting ? connection : null;
    return MultiBlocListener(
      listeners: [
        BlocListener<ConnectCubit, ConnectState>(
          listenWhen: (previous, current) =>
              current is ConnectConnected &&
              (previous is! ConnectConnected ||
                  previous.client != current.client),
          listener: (context, state) =>
              _attach((state as ConnectConnected).client),
        ),
        BlocListener<DownloadCubit, DownloadState>(
          listenWhen: (previous, current) => previous.status != current.status,
          listener: (context, state) {
            if (state.status == DownloadStatus.paused) {
              _resumePaused();
            } else if (state.status != DownloadStatus.running) {
              _resumeOn = null;
            }
          },
        ),
      ],
      // A mode replaces the picker in place, so back leaves the mode
      // instead of popping the app's only route.
      child: PopScope(
        canPop: mode == null,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          for (final handler in _backHandlers.reversed) {
            if (handler()) return;
          }
          context.read<ModeCubit>().leave();
        },
        child: _ModeBackHandlers(
          handlers: _backHandlers,
          child: AttachedClient(
            client: reconnecting == null ? client : null,
            child: Stack(
              fit: StackFit.expand,
              children: [
                IgnorePointer(
                  ignoring: reconnecting != null,
                  child: client == null
                      ? const SizedBox.shrink()
                      : _screenFor(mode, client),
                ),
                if (reconnecting != null)
                  ReconnectingOverlay(state: reconnecting),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// A new client keeps the mode going: Browse resumes a paused download.
  /// A download still running on the dead client resumes once it pauses.
  /// Remote is left when the new client offers no remote control.
  void _attach(CameraClient client) {
    final modes = context.read<ModeCubit>();
    if (modes.state == OperatingMode.remoteShooting &&
        client.remoteControl == null) {
      modes.leave();
    }
    final status = context.read<DownloadCubit>().state.status;
    _resumeOn =
        status == DownloadStatus.running || status == DownloadStatus.paused
        ? client
        : null;
    _resumePaused();
  }

  /// Resumes a paused download once on the client that came after it, while
  /// that client is still the connected one. Remote resumes only its own
  /// downloads; a Browse batch it passes over waits for a manual Resume.
  void _resumePaused() {
    final client = _resumeOn;
    final download = context.read<DownloadCubit>();
    final connection = context.read<ConnectCubit>().state;
    if (client == null ||
        download.state.status != DownloadStatus.paused ||
        connection is! ConnectConnected ||
        connection.client != client) {
      return;
    }
    _resumeOn = null;
    switch (context.read<ModeCubit>().state) {
      case OperatingMode.browse:
        unawaited(download.resume(client));
      case OperatingMode.remoteShooting:
        unawaited(download.resume(client, origin: DownloadOrigin.remote));
      case OperatingMode.autoUpload || OperatingMode.liveShare || null:
        break;
    }
  }

  static Widget _screenFor(OperatingMode? mode, CameraClient client) =>
      switch (mode) {
        null => ModePickerScreen(client: client),
        // Keyed by client: a reconnect lists the card again, since handles
        // may be renumbered per session.
        OperatingMode.browse => GalleryScreen(
          key: ObjectKey(client),
          client: client,
        ),
        OperatingMode.autoUpload => const AutoUploadScreen(),
        OperatingMode.liveShare => const LiveShareScreen(),
        OperatingMode.remoteShooting => RemoteShootingScreen(
          key: ObjectKey(client),
          client: client,
        ),
      };
}

class _ModeBackHandlers extends InheritedWidget {
  const _ModeBackHandlers({required this.handlers, required super.child});

  final List<bool Function()> handlers;

  @override
  bool updateShouldNotify(_ModeBackHandlers oldWidget) =>
      handlers != oldWidget.handlers;
}

/// Lets a mode handle back itself before it leaves the mode, e.g. to clear
/// a selection. [onBack] returns whether it handled back. A PopScope can't
/// do this, since ModeHost's own PopScope on the same route would leave the
/// mode on the same press.
class ModeBackInterceptor extends StatefulWidget {
  const ModeBackInterceptor({
    super.key,
    required this.onBack,
    required this.child,
  });

  final bool Function() onBack;
  final Widget child;

  @override
  State<ModeBackInterceptor> createState() => _ModeBackInterceptorState();
}

class _ModeBackInterceptorState extends State<ModeBackInterceptor> {
  List<bool Function()>? _handlers;

  bool _handle() => widget.onBack();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final handlers = context
        .dependOnInheritedWidgetOfExactType<_ModeBackHandlers>()
        ?.handlers;
    if (handlers == _handlers) return;
    _handlers?.remove(_handle);
    _handlers = handlers?..add(_handle);
  }

  @override
  void dispose() {
    _handlers?.remove(_handle);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
