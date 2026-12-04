import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'bridge.dart';
import 'model.dart';
import 'paper.dart';
import 'platform_files.dart';

enum EntryAction {
  copy,
  saveText,
  savePhoto,
  share,
  reveal,
  rename,
  export,
  downloads,
  details,
  delete,
}

String dateLabel(BuildContext context, DateTime date) =>
    MaterialLocalizations.of(context).formatMediumDate(date.toLocal());

const _dragChannel = MethodChannel('app.solune.bridge/drag');
DateTime _dragSuppressionExpires = DateTime.fromMillisecondsSinceEpoch(0);
bool _nativeDragActive = false;

bool get isDraggingOutOfSoluneBridge =>
    _nativeDragActive || DateTime.now().isBefore(_dragSuppressionExpires);

Future<void> _startNativeDrag(String format, String value) async {
  if (_nativeDragActive) return;
  _nativeDragActive = true;
  try {
    await _dragChannel.invokeMethod<bool>(format, value);
  } finally {
    _nativeDragActive = false;
    _dragSuppressionExpires = DateTime.now().add(
      const Duration(milliseconds: 500),
    );
  }
}

class EntryCard extends StatefulWidget {
  const EntryCard({
    required this.entry,
    required this.bridge,
    required this.onOpen,
    required this.onAction,
    this.compact = false,
    this.conflict = false,
    this.showPreview = true,
    this.quickTextActions = false,
    this.large = false,
    super.key,
  });
  final Entry entry;
  final Bridge bridge;
  final VoidCallback onOpen;
  final ValueChanged<EntryAction> onAction;
  final bool compact, conflict, showPreview, large;
  final bool quickTextActions;

  @override
  State<EntryCard> createState() => _EntryCardState();
}

class _EntryCardState extends State<EntryCard> {
  Account? _downloadOwner;

  @override
  void initState() {
    super.initState();
    unawaited(_restoreDownload());
  }

  @override
  void didUpdateWidget(EntryCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.bridge != oldWidget.bridge ||
        widget.entry.blob != oldWidget.entry.blob ||
        widget.bridge.account != _downloadOwner) {
      unawaited(_restoreDownload());
    }
  }

  Future<void> _restoreDownload() async {
    final bridge = widget.bridge;
    final entry = widget.entry;
    _downloadOwner = bridge.account;
    if (entry.blob == null || bridge.sessionDownloads.containsKey(entry.blob)) {
      return;
    }
    final file = await bridge.cachedFile(entry, verifyContents: false);
    if (mounted && file != null) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final EntryCard(
      :entry,
      :bridge,
      :onOpen,
      :onAction,
      :compact,
      :conflict,
      :showPreview,
      :quickTextActions,
      :large,
    ) = widget;
    final theme = Theme.of(context);
    final windows = theme.platform == TargetPlatform.windows;
    final android = theme.platform == TargetPlatform.android;
    final text = entry.kind == EntryKind.text;
    final photo = !text && PlatformFiles.isPhoto(entry.name);
    final pending = bridge.isPending(entry);
    final file = bridge.sessionDownloads[entry.blob];
    final transfer = bridge.transfers['down:${entry.blob}'];
    final icon = text
        ? Icons.subject_rounded
        : photo
        ? Icons.image_outlined
        : _fileIcon(entry.name);
    final size = compact
        ? 40.0
        : large
        ? 56.0
        : 48.0;
    final fields = [
      if (!text && bridge.personal['showSize'] != false) bytesLabel(entry.size),
      if (bridge.personal['showDate'] != false)
        dateLabel(context, entry.modified),
      if (conflict) 'Версия из конфликта',
      if (pending)
        'Синхронизация…'
      else if (!text)
        file == null ? 'В облаке' : 'Готово',
    ];
    final content = Row(
      children: [
        AnimatedContainer(
          duration: PaperMotion.of(context),
          width: size,
          height: size,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: text
                ? PaperColors.of(context).rail
                : theme.colorScheme.primaryContainer,
            borderRadius: BorderRadius.circular(13),
          ),
          child:
              bridge.personal['thumbnails'] != false &&
                  icon == Icons.image_outlined &&
                  file != null
              ? Image.file(
                  file,
                  fit: BoxFit.cover,
                  cacheWidth: 144,
                  errorBuilder: (_, _, _) =>
                      Icon(icon, color: theme.colorScheme.onPrimaryContainer),
                )
              : Icon(icon, color: theme.colorScheme.onPrimaryContainer),
        ),
        const SizedBox(width: 13),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                entry.name,
                style: theme.textTheme.titleMedium,
                maxLines: large ? 2 : 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (showPreview &&
                  text &&
                  !compact &&
                  (entry.body ?? '').trim().isNotEmpty)
                Text(
                  entry.body!.trim().replaceAll(RegExp(r'\s+'), ' '),
                  maxLines: large ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
              if (fields.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    fields.join('  ·  '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              if (transfer != null)
                ListenableBuilder(
                  listenable: transfer,
                  builder: (context, _) {
                    if (transfer.status == TransferStatus.done) {
                      return const SizedBox.shrink();
                    }
                    return Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: TransferMeter(transfer),
                    );
                  },
                ),
            ],
          ),
        ),
      ],
    );
    return PaperPanel(
      radius: (bridge.personal['radius'] as num?)?.toDouble() ?? 20,
      child: InkWell(
        onTap: pending ? null : onOpen,
        child: Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            13,
            compact ? 7 : 12,
            5,
            compact ? 7 : 12,
          ),
          child: Row(
            children: [
              Expanded(
                child: windows && !pending
                    ? _EntryDragGesture(
                        entry: entry,
                        bridge: bridge,
                        child: content,
                      )
                    : content,
              ),
              if (transfer != null)
                ListenableBuilder(
                  listenable: transfer,
                  builder: (context, _) => transfer.active
                      ? IconButton(
                          tooltip: 'Отменить скачивание',
                          onPressed: transfer.cancel,
                          icon: const Icon(Icons.close_rounded),
                        )
                      : const SizedBox.shrink(),
                ),
              if (!pending && text && quickTextActions) ...[
                IconButton.filledTonal(
                  onPressed: () => onAction(EntryAction.copy),
                  tooltip: 'Копировать текст',
                  icon: const Icon(Icons.copy_rounded),
                  style: IconButton.styleFrom(minimumSize: const Size(48, 48)),
                ),
                const SizedBox(width: 3),
                IconButton.filledTonal(
                  onPressed: () => onAction(EntryAction.saveText),
                  tooltip: 'Скачать TXT',
                  icon: const Icon(Icons.download_rounded),
                  style: IconButton.styleFrom(minimumSize: const Size(48, 48)),
                ),
              ],
              if (!pending && photo)
                IconButton.filledTonal(
                  onPressed: () => onAction(EntryAction.savePhoto),
                  tooltip: android ? 'Сохранить в галерею' : 'Сохранить фото',
                  icon: const Icon(Icons.download_rounded),
                  style: IconButton.styleFrom(minimumSize: const Size(48, 48)),
                ),
              if (!pending && !text && file != null && (windows || android))
                IconButton.filledTonal(
                  onPressed: () => onAction(
                    windows ? EntryAction.reveal : EntryAction.share,
                  ),
                  tooltip: windows
                      ? 'Показать в Проводнике'
                      : 'Поделиться файлом',
                  icon: Icon(
                    windows ? Icons.folder_open_rounded : Icons.share_rounded,
                  ),
                  style: IconButton.styleFrom(minimumSize: const Size(48, 48)),
                ),
              if (!pending)
                _EntryMenu(
                  onAction: onAction,
                  actions: {
                    EntryAction.share: 'Поделиться',
                    EntryAction.rename: 'Переименовать',
                    EntryAction.export: text ? 'Скачать TXT' : 'Сохранить как…',
                    if (!text && android)
                      EntryAction.downloads: 'Сохранить в «Загрузки»',
                    EntryAction.details: 'Информация',
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  IconData _fileIcon(String name) {
    final suffix = name.split('.').last.toLowerCase();
    if (const ['mp4', 'mkv', 'mov', 'webm'].contains(suffix)) {
      return Icons.movie_outlined;
    }
    if (const ['mp3', 'ogg', 'wav', 'flac'].contains(suffix)) {
      return Icons.headphones_outlined;
    }
    if (const ['zip', '7z', 'rar', 'jar'].contains(suffix)) {
      return Icons.folder_zip_outlined;
    }
    if (suffix == 'apk') return Icons.android_rounded;
    if (suffix == 'pdf') return Icons.picture_as_pdf_outlined;
    return Icons.insert_drive_file_outlined;
  }
}

class _EntryDragGesture extends StatefulWidget {
  const _EntryDragGesture({
    required this.entry,
    required this.bridge,
    required this.child,
  });

  final Entry entry;
  final Bridge bridge;
  final Widget child;

  @override
  State<_EntryDragGesture> createState() => _EntryDragGestureState();
}

class _EntryDragGestureState extends State<_EntryDragGesture> {
  Object? _gesture;

  Future<void> _drag() async {
    final gesture = _gesture = Object();
    final entry = widget.entry;
    final bridge = widget.bridge;
    final owner = bridge.account;
    final messenger = ScaffoldMessenger.maybeOf(context);
    bool held() =>
        mounted &&
        identical(_gesture, gesture) &&
        identical(widget.bridge, bridge) &&
        widget.entry.revision == entry.revision &&
        bridge.account == owner;

    try {
      if (entry.kind == EntryKind.file) {
        final file = await bridge.ensureDownloaded(
          entry,
          verifyContents: false,
        );
        if (held()) await _startNativeDrag('file', file.absolute.path);
        return;
      }
      final body = entry.body ?? '';
      if (body.isEmpty) return;
      if (utf8.encode(body).length <= 4096) {
        await _startNativeDrag('text', body);
        return;
      }
      final textFile = await PlatformFiles.makeText(entry.name, body);
      try {
        if (held()) await _startNativeDrag('file', textFile.absolute.path);
      } finally {
        await textFile.parent.delete(recursive: true);
      }
    } catch (error) {
      if (!held()) return;
      messenger?.showSnackBar(SnackBar(content: Text(errorLabel(error))));
    } finally {
      if (identical(_gesture, gesture)) _gesture = null;
    }
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.grab,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      supportedDevices: const {PointerDeviceKind.mouse},
      onPanStart: (_) => unawaited(_drag()),
      onPanEnd: (_) => _gesture = null,
      onPanCancel: () => _gesture = null,
      child: widget.child,
    ),
  );
}

class _EntryMenu extends StatelessWidget {
  const _EntryMenu({required this.actions, required this.onAction});

  final Map<EntryAction, String> actions;
  final ValueChanged<EntryAction> onAction;

  @override
  Widget build(BuildContext context) {
    final duration = PaperMotion.of(context);
    return PopupMenuButton<EntryAction>(
      tooltip: 'Действия с записью',
      icon: const Icon(Icons.more_vert_rounded),
      popUpAnimationStyle: duration == Duration.zero
          ? AnimationStyle.noAnimation
          : AnimationStyle(duration: duration, curve: Curves.easeOutCubic),
      onSelected: onAction,
      itemBuilder: (context) => [
        for (final action in actions.entries)
          PopupMenuItem(value: action.key, child: Text(action.value)),
        _DeleteMenuItem(duration),
      ],
    );
  }
}

class _DeleteMenuItem extends PopupMenuEntry<EntryAction> {
  const _DeleteMenuItem(this.duration);
  final Duration duration;

  @override
  double get height => 48;

  @override
  bool represents(EntryAction? value) => value == EntryAction.delete;

  @override
  State<_DeleteMenuItem> createState() => _DeleteMenuItemState();
}

class _DeleteMenuItemState extends State<_DeleteMenuItem> {
  bool _confirm = false;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return InkWell(
      onTap: () {
        if (_confirm) {
          Navigator.pop(context, EntryAction.delete);
        } else {
          setState(() => _confirm = true);
        }
      },
      child: AnimatedContainer(
        duration: widget.duration,
        constraints: BoxConstraints(minHeight: widget.height, minWidth: 188),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        color: _confirm ? colors.errorContainer : Colors.transparent,
        child: Row(
          children: [
            Icon(Icons.delete_outline_rounded, size: 20, color: colors.error),
            const SizedBox(width: 8),
            Flexible(child: Text(_confirm ? 'Нажмите ещё раз' : 'Удалить')),
          ],
        ),
      ),
    );
  }
}

class TransferMeter extends StatelessWidget {
  const TransferMeter(this.item, {super.key});
  final Transfer item;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final percent = item.size == 0
        ? 0.0
        : (item.moved / item.size).clamp(0.0, 1.0);
    final seconds = item.speed > 0
        ? ((item.size - item.moved) / item.speed).ceil()
        : 0;
    final remaining = switch (seconds) {
      <= 0 => '',
      < 60 => '  ·  ≈ $seconds с',
      < 3600 => '  ·  ≈ ${(seconds / 60).ceil()} мин',
      _ => '  ·  ≈ ${seconds ~/ 3600} ч ${(seconds % 3600) ~/ 60} мин',
    };
    final label = switch (item.status) {
      TransferStatus.queued => 'Ожидает передачи',
      TransferStatus.waitingConnection =>
        'Ожидает связи · повторится автоматически',
      TransferStatus.running =>
        percent >= 1
            ? 'Проверка…'
            : '${bytesLabel(item.moved)} / ${bytesLabel(item.size)}  ·  ${(percent * 100).floor()}%'
                  '${item.speed > 0 ? '  ·  ${bytesLabel(item.speed)}/с' : ''}'
                  '$remaining',
      TransferStatus.done => item.downloading ? 'Готово' : 'Загружено',
      TransferStatus.cancelled => 'Отменено',
      TransferStatus.failed => item.error ?? 'Ошибка передачи',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (item.status == TransferStatus.running) ...[
          TweenAnimationBuilder<double>(
            duration: PaperMotion.of(context),
            tween: Tween(end: percent),
            builder: (context, value, _) => LinearProgressIndicator(
              value: item.size == 0 ? null : value,
              borderRadius: BorderRadius.circular(4),
              semanticsLabel: 'Прогресс передачи',
            ),
          ),
          const SizedBox(height: 5),
        ],
        Text(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: item.status == TransferStatus.failed
                ? theme.colorScheme.error
                : item.status == TransferStatus.done
                ? PaperColors.of(context).success
                : theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class TransferCard extends StatelessWidget {
  const TransferCard(this.bridge, this.item, {super.key});
  final Bridge bridge;
  final Transfer item;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: item,
    builder: (context, _) {
      return PaperPanel(
        padding: const EdgeInsets.fromLTRB(13, 10, 4, 10),
        child: Row(
          children: [
            Icon(
              item.downloading ? Icons.download_rounded : Icons.upload_rounded,
              size: 24,
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.name,
                    style: Theme.of(context).textTheme.titleMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 5),
                  TransferMeter(item),
                ],
              ),
            ),
            if (item.active)
              IconButton(
                tooltip: 'Отменить передачу',
                onPressed: item.cancel,
                icon: const Icon(Icons.close_rounded),
              )
            else ...[
              if (item.status != TransferStatus.done)
                IconButton(
                  tooltip: 'Повторить',
                  onPressed: () => bridge.retry(item),
                  icon: const Icon(Icons.replay_rounded),
                ),
              IconButton(
                tooltip: 'Убрать из списка',
                onPressed: () => bridge.dismiss(item),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ],
        ),
      );
    },
  );
}
