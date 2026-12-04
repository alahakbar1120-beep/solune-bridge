import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import 'bridge.dart';
import 'cards.dart';
import 'editor.dart';
import 'library_page.dart';
import 'model.dart';
import 'paper.dart';
import 'photo_editor.dart';
import 'platform_files.dart';
import 'settings_page.dart';

class BridgeShell extends StatefulWidget {
  const BridgeShell(this.bridge, {super.key});
  final Bridge bridge;
  @override
  State<BridgeShell> createState() => _BridgeShellState();
}

class _BridgeShellState extends State<BridgeShell> with WidgetsBindingObserver {
  static const _tray = MethodChannel('app.solune.bridge/tray');
  static const _labels = ['Главная', 'История', 'Настройки'];
  static const _icons = [
    Icons.home_outlined,
    Icons.history_rounded,
    Icons.settings_outlined,
  ];
  static const _selectedIcons = [
    Icons.home_rounded,
    Icons.history_rounded,
    Icons.settings_rounded,
  ];
  late int _tab;
  bool _dragging = false;
  bool _picking = false;
  bool _receiving = false;
  bool _keepingTransfer = false;
  bool _askingToClose = false;
  bool _editing = false;
  final Set<String> _checking = {};
  final Set<String> _savingPhotos = {};
  final List<(File, String)> _inbox = [];
  Bridge get bridge => widget.bridge;

  @override
  void initState() {
    super.initState();
    final pref = bridge.personal;
    _tab =
        ((pref[pref['restoreTab'] == true ? 'lastTab' : 'startTab'] as int?) ??
                0)
            .clamp(0, 2);
    WidgetsBinding.instance.addObserver(this);
    bridge.addListener(_onBridge);
    if (Platform.isWindows) {
      _tray.setMethodCallHandler(_onTray);
      unawaited(_configureWindow());
    }
    if (Platform.isAndroid) {
      PlatformFiles.channel.setMethodCallHandler(_onNative);
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(_takeShared()),
      );
    }
  }

  Future<void> _configureWindow() async {
    await windowManager.ensureInitialized();
    if (!mounted) return;
    await windowManager.setMinimumSize(const Size(430, 420));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      bridge.setSyncForeground(true);
      if (Platform.isAndroid) unawaited(_takeShared());
    } else if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      bridge.setSyncForeground(false);
    }
  }

  Future<Object?> _onTray(MethodCall call) async {
    switch (call.method) {
      case 'visibility':
        bridge.setSyncForeground(call.arguments == true);
        return null;
      case 'exitRequested':
        return _confirmExit();
      default:
        throw MissingPluginException();
    }
  }

  Future<bool> _confirmExit() async {
    if (_askingToClose) return false;
    _askingToClose = true;
    try {
      if (bridge.busy) {
        await windowManager.show();
        await windowManager.focus();
        bridge.setSyncForeground(true);
        if (!mounted) return false;
        final confirm = await paperDialog<bool>(
          context,
          (context) => AlertDialog(
            title: const Text('Закрыть Solune Bridge?'),
            content: const Text(
              'Идёт передача или сохранение данных. Закрытие прервёт операцию.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Продолжить работу'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Закрыть'),
              ),
            ],
          ),
        );
        if (confirm != true) return false;
      }
      if (await bridge.flushEditor?.call() == false) {
        await windowManager.show();
        await windowManager.focus();
        _notice('Сохраните локальный черновик перед закрытием.');
        return false;
      }
      return true;
    } finally {
      _askingToClose = false;
    }
  }

  void _onBridge() {
    if (!Platform.isAndroid) return;
    final active = bridge.transfers.values.any((item) => item.active);
    if (active == _keepingTransfer) return;
    _keepingTransfer = active;
    unawaited(_keepTransfer(active));
  }

  Future<void> _keepTransfer(bool active) async {
    try {
      await PlatformFiles.channel.invokeMethod<void>('keepTransfer', active);
    } on PlatformException {
      if (active && mounted) {
        _notice('Оставьте приложение открытым до окончания передачи.');
      }
    }
  }

  Future<void> _onNative(MethodCall call) async {
    if (call.method == 'sharedAvailable') {
      await _takeShared();
    } else if (call.method == 'sharedError') {
      _notice('Не удалось прочитать переданный файл.');
    } else if (call.method == 'installError') {
      _notice('Не удалось открыть установщик Android.');
    } else if (call.method == 'transferLimit') {
      for (final item in bridge.transfers.values.where((item) => item.active)) {
        item.cancel();
      }
      _notice(
        'Android остановил фоновую передачу. Откройте приложение и повторите.',
      );
    }
  }

  Future<void> _takeShared() async {
    if (_receiving || !mounted) return;
    _receiving = true;
    try {
      while (mounted) {
        final pending = await PlatformFiles.channel.invokeListMethod<Map>(
          'takeShared',
        );
        if (!mounted || pending == null || pending.isEmpty) return;
        for (final item in pending) {
          final path = item['path'];
          final name = item['name'];
          if (path is String && name is String) _inbox.add((File(path), name));
        }
        if (_inbox.isEmpty) return;
        final batch = List.of(_inbox);
        _inbox.clear();
        if (batch.length == 1 &&
            PlatformFiles.isPhoto(batch.single.$2) &&
            !_picking &&
            !_editing) {
          final (source, name) = batch.single;
          _picking = true;
          try {
            await _preparePhoto(source, name, temporary: true);
          } finally {
            _picking = false;
          }
          continue;
        }
        final confirm = await paperDialog<bool>(
          context,
          (context) => AlertDialog(
            title: const Text('Отправить файлы в Koofr?'),
            scrollable: true,
            content: Text(batch.map((item) => item.$2).join('\n')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Отправить'),
              ),
            ],
          ),
        );
        if (confirm == true && mounted) {
          await _sendFiles(batch, temporary: true);
        } else {
          for (final item in batch) {
            await _discardIncoming(item.$1);
          }
        }
      }
    } catch (error) {
      if (mounted) _notice(errorLabel(error));
    } finally {
      _receiving = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    bridge.removeListener(_onBridge);
    if (Platform.isAndroid) {
      PlatformFiles.channel.setMethodCallHandler(null);
      if (_keepingTransfer) unawaited(_keepTransfer(false));
    }
    if (Platform.isWindows) {
      _tray.setMethodCallHandler(null);
    }
    super.dispose();
  }

  void _notice(String label, {bool success = false}) {
    if (!mounted || (success && bridge.personal['notifications'] == false)) {
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(label)));
  }

  void _feedback() {
    if (bridge.personal['sound'] == true) {
      unawaited(SystemSound.play(SystemSoundType.click));
    }
    if (Platform.isAndroid && bridge.personal['haptics'] == true) {
      unawaited(HapticFeedback.selectionClick());
    }
  }

  Future<void> _selectTab(int value) async {
    if (_tab == value) return;
    _feedback();
    setState(() => _tab = value);
    try {
      await bridge.setPersonal('lastTab', value);
    } catch (error) {
      _notice(errorLabel(error));
    }
  }

  Future<void> _sendFiles(
    Iterable<(File, String)> files, {
    bool temporary = false,
  }) async {
    var queued = false;
    for (final (file, name) in files) {
      try {
        bridge.upload(file, name, temporary: temporary);
        queued = true;
      } catch (error) {
        _notice('$name · ${errorLabel(error)}');
        if (temporary) unawaited(_discardIncoming(file));
      }
    }
    if (queued && mounted && bridge.returnHomeAfterSend) await _selectTab(0);
  }

  Future<void> _discardIncoming(File file) async {
    try {
      await file.delete();
      await file.parent.delete();
    } on FileSystemException {
      // The system can reclaim this cache independently.
    }
  }

  Future<void> _pick() async {
    if (_picking || bridge.clearing) return;
    _picking = true;
    _feedback();
    try {
      final selected = await openFiles();
      if (!mounted) return;
      await _sendFiles(selected.map((file) => (File(file.path), file.name)));
    } catch (error) {
      _notice(errorLabel(error));
    } finally {
      _picking = false;
    }
  }

  Future<void> _pickPhoto() async {
    if (_picking || bridge.clearing) return;
    _picking = true;
    _feedback();
    try {
      if (Platform.isAndroid) {
        final selected = await PlatformFiles.pickAndroidPhotos();
        if (!mounted) {
          for (final (file, _) in selected) {
            await _discardIncoming(file);
          }
        } else if (selected.length == 1) {
          final (file, name) = selected.single;
          await _preparePhoto(file, name, temporary: true);
        } else {
          await _sendFiles(selected, temporary: true);
        }
        return;
      }
      final selected = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'Фото',
            extensions: PlatformFiles.photoExtensions,
            mimeTypes: ['image/*'],
          ),
        ],
      );
      if (!mounted || selected == null) return;
      await _preparePhoto(File(selected.path), selected.name);
    } catch (error) {
      _notice(errorLabel(error));
    } finally {
      _picking = false;
    }
  }

  Future<void> _preparePhoto(
    File source,
    String name, {
    bool temporary = false,
  }) async {
    var keepSource = false;
    try {
      if (!PlatformFiles.isPhoto(name)) {
        throw const BridgeError('Выберите файл изображения.');
      }
      final returnHome = bridge.returnHomeAfterSend;
      final photo = await Navigator.of(context).push<PreparedPhoto>(
        MaterialPageRoute(
          builder: (_) => PhotoEditorPage(
            source,
            name,
            closeAfterSend: returnHome,
            onSend: (photo) async {
              if (!temporary || photo.temporary || returnHome) {
                bridge.upload(
                  photo.file,
                  photo.name,
                  temporary: temporary || photo.temporary,
                );
                keepSource = temporary && !photo.temporary;
                return;
              }
              final folder = await source.parent.parent.createTemp('photo-');
              final copy = File('${folder.path}/source');
              try {
                await source.copy(copy.path);
                bridge.upload(copy, photo.name, temporary: true);
              } catch (_) {
                await _discardIncoming(copy);
                rethrow;
              }
            },
          ),
        ),
      );
      if (photo != null && mounted) await _selectTab(0);
    } finally {
      if (temporary && !keepSource) await _discardIncoming(source);
    }
  }

  Future<void> _edit({Entry? entry, Draft? draft}) async {
    if (_editing) return;
    _editing = true;
    _feedback();
    final cached =
        draft ??
        (entry == null
            ? null
            : bridge.drafts
                  .where((item) => item.base?.revision == entry.revision)
                  .firstOrNull);
    final initial =
        cached ??
        Draft(newId(), entry?.name ?? 'Новый текст', entry?.body ?? '', entry);
    try {
      final sent = await Navigator.of(context).push<bool>(
        MaterialPageRoute<bool>(
          builder: (_) => EditorPage(bridge, initial, restore: cached != null),
        ),
      );
      if (sent == true && mounted) await _selectTab(0);
    } finally {
      _editing = false;
    }
  }

  Future<void> _open(Entry entry) async {
    if (entry.kind == EntryKind.text) {
      await _edit(entry: entry);
      return;
    }
    if (!_checking.add(entry.blob!)) return;
    _feedback();
    try {
      final known =
          bridge.sessionDownloads.containsKey(entry.blob) ||
          await bridge.hasDownloadRecord(entry);
      final local = await bridge.cachedFile(entry);
      if (!mounted) return;
      if (local != null) {
        await PlatformFiles.open(local);
        setState(() {});
      } else if (known) {
        final confirmed = await paperDialog<bool>(
          context,
          (context) => AlertDialog(
            title: const Text('Скачать файл снова?'),
            content: const Text(
              'Локальная копия перемещена, удалена или изменилась.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Скачать'),
              ),
            ],
          ),
        );
        if (confirmed == true) bridge.download(entry);
      } else {
        bridge.download(entry);
      }
    } catch (error) {
      _notice(errorLabel(error));
    } finally {
      _checking.remove(entry.blob);
    }
  }

  Future<File> _ensureFile(Entry entry) => entry.kind == EntryKind.text
      ? PlatformFiles.makeText(entry.name, entry.body!)
      : bridge.ensureDownloaded(entry);

  Future<void> _onAction(Entry entry, EntryAction action) async {
    try {
      switch (action) {
        case EntryAction.copy:
          await Clipboard.setData(ClipboardData(text: entry.body!));
          _notice('Текст скопирован.', success: true);
        case EntryAction.saveText:
        case EntryAction.export when entry.kind == EntryKind.text:
          final folder = Platform.isWindows
              ? await bridge.downloadFolderForName('note.txt')
              : null;
          if (mounted &&
              await PlatformFiles.saveText(entry.name, entry.body!, folder)) {
            _notice('Текст сохранён в TXT.', success: true);
          }
        case EntryAction.savePhoto:
          if (!_savingPhotos.add(entry.blob!)) return;
          try {
            final file = await _ensureFile(entry);
            if (!mounted) return;
            final folder = Platform.isWindows
                ? await bridge.downloadFolderForName(entry.name)
                : null;
            if (await PlatformFiles.savePhoto(file, folder)) {
              _notice(
                Platform.isAndroid
                    ? 'Фото сохранено в альбом Solune Bridge.'
                    : 'Фото сохранено.',
                success: true,
              );
            }
          } finally {
            _savingPhotos.remove(entry.blob);
          }
        case EntryAction.delete:
          await bridge.delete(entry);
        case EntryAction.rename:
          final result = await paperDialog<String>(
            context,
            (_) => _RenameDialog(entry.name),
          );
          if (result != null) await bridge.rename(entry, result);
        case EntryAction.details:
          await _details(entry);
        case EntryAction.share:
          final file = await _ensureFile(entry);
          if (mounted) await PlatformFiles.share(file);
        case EntryAction.reveal:
          final file = await bridge.cachedFile(entry, verifyContents: false);
          if (!mounted) return;
          if (file == null) {
            setState(() {});
            throw const BridgeError('Локальная копия файла недоступна.');
          }
          await PlatformFiles.reveal(file);
        case EntryAction.export || EntryAction.downloads:
          final file = await _ensureFile(entry);
          final saved =
              mounted &&
              await PlatformFiles.export(
                file,
                standard: action == EntryAction.downloads,
              );
          if (saved) _notice('Файл сохранён.', success: true);
      }
    } catch (error) {
      _notice(errorLabel(error));
    }
  }

  Future<void> _details(Entry entry) async {
    final text = entry.kind == EntryKind.text;
    final result = await paperDialog<bool>(
      context,
      (context) => AlertDialog(
        title: const Text('Информация'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(entry.name, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            Text('Тип · ${text ? 'Текст' : PlatformFiles.mime(entry.name)}'),
            Text('Размер · ${bytesLabel(entry.size)}'),
            Text('Создано · ${dateLabel(context, entry.created)}'),
            Text('Изменено · ${dateLabel(context, entry.modified)}'),
            if (entry.device.isNotEmpty)
              Text('Последнее устройство · ${entry.device}'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Закрыть'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (!mounted || result != true) return;
    final confirmed = await paperDialog<bool>(
      context,
      (context) => AlertDialog(
        title: const Text('Удалить запись из Koofr?'),
        content: Text(entry.name),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed == true) await bridge.delete(entry);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = Platform.isWindows && constraints.maxWidth >= 900;
      final desktop = Platform.isWindows;
      final colors = Theme.of(context).colorScheme;
      final paper = PaperColors.of(context);
      final body = SafeArea(
        bottom: desktop,
        child: Row(
          children: [
            if (desktop) _desktopNavigation(wide),
            Expanded(
              child: Column(
                children: [
                  _topBar(wide),
                  Expanded(
                    child: Center(
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: wide ? 28 : 13,
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 980),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              for (var index = 0; index < 3; index++)
                                IgnorePointer(
                                  ignoring: _tab != index,
                                  child: ExcludeSemantics(
                                    excluding: _tab != index,
                                    child: ExcludeFocus(
                                      excluding: _tab != index,
                                      child: AnimatedOpacity(
                                        opacity: _tab == index ? 1 : 0,
                                        duration: PaperMotion.of(context),
                                        child: index == 2
                                            ? (_tab == 2
                                                  ? SettingsPage(
                                                      bridge,
                                                      _notice,
                                                    )
                                                  : const SizedBox.shrink())
                                            : LibraryPage(
                                                bridge: bridge,
                                                history: index == 1,
                                                onSend: _pick,
                                                onPhoto: _pickPhoto,
                                                onText: _edit,
                                                onDraft: (draft) =>
                                                    _edit(draft: draft),
                                                onOpen: _open,
                                                onAction: _onAction,
                                              ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
      return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.f5): () =>
              unawaited(bridge.refresh()),
          const SingleActivator(LogicalKeyboardKey.keyO, control: true): _pick,
          const SingleActivator(LogicalKeyboardKey.keyN, control: true): _edit,
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            body: desktop
                ? DropTarget(
                    onDragEntered: (_) {
                      if (isDraggingOutOfSoluneBridge) return;
                      setState(() => _dragging = true);
                    },
                    onDragExited: (_) {
                      if (isDraggingOutOfSoluneBridge) return;
                      setState(() => _dragging = false);
                    },
                    onDragDone: (details) async {
                      setState(() => _dragging = false);
                      if (isDraggingOutOfSoluneBridge) return;
                      final files = details.files
                          .whereType<DropItemFile>()
                          .map((file) => (File(file.path), file.name))
                          .toList();
                      final textDrops = files
                          .where(
                            (item) => p
                                .basename(item.$1.path)
                                .startsWith('SoluneBridge-Drop-'),
                          )
                          .toList();
                      final regularFiles = files
                          .where((item) => !textDrops.contains(item))
                          .toList();
                      await _sendFiles(regularFiles);
                      if (mounted && textDrops.isNotEmpty) {
                        await _sendFiles(textDrops, temporary: true);
                      }
                    },
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        body,
                        IgnorePointer(
                          child: AnimatedOpacity(
                            opacity: _dragging ? 1 : 0,
                            duration: PaperMotion.of(context),
                            child: Container(
                              margin: const EdgeInsets.all(9),
                              decoration: BoxDecoration(
                                color: paper.highlight.withValues(alpha: .93),
                                border: Border.all(
                                  color: colors.primary,
                                  width: 2,
                                ),
                                borderRadius: BorderRadius.circular(18),
                              ),
                              child: Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.cloud_upload_outlined,
                                      size: 46,
                                      color: colors.primary,
                                    ),
                                    const SizedBox(height: 13),
                                    Text(
                                      'Отпустите файлы здесь',
                                      style: Theme.of(context)
                                          .textTheme
                                          .headlineMedium,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                : body,
            bottomNavigationBar: desktop
                ? null
                : NavigationBar(
                    selectedIndex: _tab,
                    onDestinationSelected: _selectTab,
                    animationDuration: PaperMotion.of(context),
                    destinations: [
                      for (var index = 0; index < _labels.length; index++)
                        NavigationDestination(
                          icon: Icon(_icons[index]),
                          selectedIcon: Icon(_selectedIcons[index]),
                          label: _labels[index],
                        ),
                    ],
                  ),
          ),
        ),
      );
    },
  );

  Widget _desktopNavigation(bool wide) {
    final theme = Theme.of(context);
    return Container(
      width: wide ? 224 : 66,
      decoration: BoxDecoration(
        color: PaperColors.of(context).rail,
        border: Border(right: BorderSide(color: PaperColors.of(context).line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: wide ? 19 : 12,
              vertical: 20,
            ),
            child: Row(
              children: [
                BrandMark(size: wide ? 42 : 38),
                if (wide) ...[
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      'Solune Bridge',
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                ],
              ],
            ),
          ),
          for (var index = 0; index < _labels.length; index++)
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: wide ? 13 : 7,
                vertical: 3,
              ),
              child: Semantics(
                selected: _tab == index,
                child: Tooltip(
                  message: wide ? '' : _labels[index],
                  child: Material(
                    color: Colors.transparent,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(13),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => _selectTab(index),
                      child: AnimatedContainer(
                        duration: PaperMotion.of(context),
                        height: 49,
                        color: _tab == index
                            ? theme.colorScheme.primaryContainer
                            : Colors.transparent,
                        padding: EdgeInsets.symmetric(
                          horizontal: wide ? 12 : 0,
                        ),
                        child: Row(
                          mainAxisAlignment: wide
                              ? MainAxisAlignment.start
                              : MainAxisAlignment.center,
                          children: [
                            Icon(
                              _tab == index
                                  ? _selectedIcons[index]
                                  : _icons[index],
                              color: _tab == index
                                  ? theme.colorScheme.primary
                                  : null,
                            ),
                            if (wide) ...[
                              const SizedBox(width: 12),
                              Flexible(
                                child: Text(
                                  _labels[index],
                                  maxLines: 1,
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontSize: 15,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _topBar(bool wide) {
    final theme = Theme.of(context);
    final (label, icon) = switch (bridge.status) {
      CloudStatus.connected => ('Koofr', Icons.cloud_done_outlined),
      CloudStatus.connecting => ('Подключение…', Icons.cloud_sync_outlined),
      CloudStatus.offline => ('Нет связи', Icons.cloud_off_outlined),
    };
    final foreground = bridge.status == CloudStatus.connected
        ? PaperColors.of(context).success
        : theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: EdgeInsets.fromLTRB(wide ? 27 : 14, 9, wide ? 23 : 9, 7),
      child: Row(
        children: [
          if (!wide) ...[
            if (!Platform.isWindows) ...[
              const BrandMark(size: 31),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Text(
                'Solune Bridge',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium,
              ),
            ),
          ],
          const Spacer(),
          if (bridge.syncSeconds != Bridge.smartSync)
            IconButton(
              onPressed: bridge.refresh,
              tooltip: 'Обновить',
              icon: const Icon(Icons.refresh_rounded),
            ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 150),
            child: Tooltip(
              message: bridge.syncError ?? label,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: foreground.withValues(alpha: .09),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 17, color: foreground),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: foreground,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RenameDialog extends StatefulWidget {
  const _RenameDialog(this.name);
  final String name;
  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _name = TextEditingController(text: widget.name);
  String? _error;
  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    try {
      Navigator.pop(context, validateName(_name.text));
    } on BridgeError catch (error) {
      setState(() => _error = error.message);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Переименовать'),
    content: TextField(
      controller: _name,
      autofocus: true,
      onSubmitted: (_) => _save(),
      decoration: InputDecoration(labelText: 'Новое имя', errorText: _error),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(onPressed: _save, child: const Text('Сохранить')),
    ],
  );
}
