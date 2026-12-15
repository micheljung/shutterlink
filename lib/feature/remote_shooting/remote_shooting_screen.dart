import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../data/download_history.dart';
import '../../data/settings_repository.dart';
import '../../ptp/remote_control.dart';
import '../../ptpip/camera_client.dart';
import '../download/download_cubit.dart';
import '../download/download_state.dart';
import '../history/download_history_cubit.dart';
import '../mode/attached_client.dart';
import '../mode/mode_back_button.dart';
import '../mode/operating_mode.dart';
import '../settings/settings_cubit.dart';
import '../spacing.dart';
import '../upload/upload_status_indicator.dart';
import 'remote_shooting_cubit.dart';

/// Remote: fires the camera's shutter and offers the latest shot for
/// download. Live view and settings are still to come.
class RemoteShootingScreen extends StatelessWidget {
  const RemoteShootingScreen({super.key, required this.client});

  /// A client with a remote control.
  final CameraClient client;

  static const shutterLabel = 'Shoot';
  static const downloadLabel = 'Download';
  static const resumeLabel = 'Resume';
  static const noShotText = 'Shots you take appear here.';
  static const savedText = 'Saved to this phone';
  static const notTakenText = 'The camera took no photo. Check the focus.';
  static const busyText = 'The camera is busy. Try again in a moment.';
  static const failedText = 'Could not take a photo.';
  static const liveViewReducedText = 'Live view reduced during download';
  static const otherDownloadText = 'Another download is running';
  static const browsePausedText = 'Browse download paused';
  static const remotePausedText = 'Download paused';

  static String downloadingText(double progress) =>
      'Downloading ${(progress * 100).round()}%';

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => RemoteShootingCubit(client)..start(),
    child: _RemoteShootingView(client: client),
  );
}

class _RemoteShootingView extends StatelessWidget {
  const _RemoteShootingView({required this.client});

  final CameraClient client;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<RemoteShootingCubit>().state;
    final attached = AttachedClient.allows(context, client);
    return Scaffold(
      appBar: AppBar(
        leading: const ModeBackButton(),
        title: Text(OperatingMode.remoteShooting.label),
        actions: const [UploadStatusIndicator()],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(Spacing.large),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: _LatestShot(state: state)),
              const SizedBox(height: Spacing.large),
              _DownloadRow(client: client, state: state, attached: attached),
              const SizedBox(height: Spacing.large),
              FilledButton.icon(
                icon: const Icon(Icons.camera),
                label: const Text(RemoteShootingScreen.shutterLabel),
                onPressed: !state.ready || state.triggering || !attached
                    ? null
                    : () => _trigger(context),
              ),
            ],
          ),
        ),
      ),
    );
  }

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

  static void _show(ScaffoldMessengerState messenger, String message) =>
      messenger.showSnackBar(SnackBar(content: Text(message)));
}

class _LatestShot extends StatelessWidget {
  const _LatestShot({required this.state});

  final RemoteShootingState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final latest = state.latest;
    final thumbnail = state.thumbnail;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(Spacing.large),
      ),
      child: Center(
        child: switch ((latest, thumbnail)) {
          (null, _) => Text(
            RemoteShootingScreen.noShotText,
            style: theme.textTheme.bodyLarge,
          ),
          (final latest?, null) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (state.thumbnailFailed)
                const Icon(Icons.broken_image_outlined)
              else
                const CircularProgressIndicator(),
              const SizedBox(height: Spacing.medium),
              Text(latest.baseName),
            ],
          ),
          (final latest?, final thumbnail?) => Semantics(
            label: latest.baseName,
            image: true,
            child: Image.memory(
              thumbnail,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) =>
                  const Icon(Icons.broken_image_outlined),
            ),
          ),
        },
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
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
