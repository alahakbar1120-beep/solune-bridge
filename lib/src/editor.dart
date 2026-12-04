import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'bridge.dart';
import 'model.dart';
import 'paper.dart';
import 'platform_files.dart';

class EditorPage extends StatefulWidget {
  const EditorPage(
    this.bridge,
    this.initial, {
    this.restore = false,
    super.key,
  });
  final Bridge bridge;
  final Draft initial;
  final bool restore;

  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> with WidgetsBindingObserver {
  late final _title = TextEditingController(text: widget.initial.name);
  late final _text = TextEditingController(text: widget.initial.body);
  late Draft _current = widget.initial;
  Timer? _debounce;
  bool _dirty = false;
  bool _saving = false;
  bool _exiting = false;
  String? _error;
  Future<bool>? _savingDraftBeforePublish;

  Bridge get bridge => widget.bridge;
  Draft get _snapshot =>
      Draft(_current.id, _title.text, _text.text, _current.base);

  @override
  void initState() {
    super.initState();
    _dirty = widget.restore;
    bridge.flushEditor = () => _savingDraftBeforePublish ?? _saveLocal();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && !_saving) unawaited(_saveLocal());
  }

  void _changed(String _) {
    if (_saving) return;
    _debounce?.cancel();
    _debounce = Timer(
      const Duration(milliseconds: 280),
      () => unawaited(_saveLocal()),
    );
    if (!_dirty || _error != null) {
      setState(() {
        _dirty = true;
        _error = null;
      });
    }
  }

  Future<bool> _saveLocal() async {
    if (!_dirty) return true;
    try {
      await bridge.saveDraft(_snapshot);
      return true;
    } catch (error) {
      if (mounted) setState(() => _error = errorLabel(error));
      return false;
    }
  }

  Future<void> _saveCloud() async {
    if (_saving || _exiting) return;
    _debounce?.cancel();
    setState(() {
      _saving = true;
      _error = null;
    });
    final draft = _snapshot;
    final messenger = ScaffoldMessenger.of(context);
    final savedLocally = _savingDraftBeforePublish = _saveLocal();
    try {
      if (!await savedLocally) return;
      final saved = await bridge.saveText(draft);
      if (!mounted) return;
      setState(() {
        _current = Draft(newId(), saved.name, saved.body!, saved);
        _dirty = false;
      });
      if (!_exiting && bridge.returnHomeAfterSend) {
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      final label = errorLabel(error);
      if (mounted && !_exiting) {
        setState(() => _error = label);
      } else if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text(label)));
      }
    } finally {
      _savingDraftBeforePublish = null;
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _exit() async {
    if (_exiting) return;
    _exiting = true;
    _debounce?.cancel();
    final persisted = await (_savingDraftBeforePublish ?? _saveLocal());
    if (!mounted) return;
    if (persisted) {
      Navigator.of(context).pop();
    } else {
      _exiting = false;
    }
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _text.text));
    if (mounted) _message('Текст скопирован.');
  }

  Future<void> _paste() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text;
      if (!mounted || _saving || _exiting || text == null || text.isEmpty) {
        return;
      }
      _text.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      _changed(text);
    } on PlatformException {
      if (mounted) _message('Не удалось прочитать буфер обмена.');
    }
  }

  void _clearText() {
    _text.clear();
    _changed('');
  }

  Future<void> _export() async {
    try {
      final folder = Platform.isWindows
          ? await bridge.downloadFolderForName('note.txt')
          : null;
      final success = await PlatformFiles.saveText(
        _title.text,
        _text.text,
        folder,
      );
      if (mounted && success) _message('TXT сохранён.');
    } catch (error) {
      if (mounted) _message(errorLabel(error));
    }
  }

  void _message(String message) {
    if (bridge.personal['notifications'] == false &&
        message.endsWith('сохранён.')) {
      return;
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    bridge.flushEditor = null;
    _debounce?.cancel();
    _title.dispose();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _exit();
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyS, control: true):
              _saveCloud,
        },
        child: Scaffold(
          appBar: AppBar(
            backgroundColor: theme.scaffoldBackgroundColor,
            leading: BackButton(onPressed: _exit),
            title: Text(
              _current.base == null ? 'Новый текст' : 'Редактор текста',
            ),
          ),
          body: SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final padding = constraints.maxWidth >= 650 ? 30.0 : 16.0;
                return Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 850),
                    child: SingleChildScrollView(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: EdgeInsets.all(padding),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            controller: _title,
                            onChanged: _changed,
                            enabled: !_saving,
                            decoration: const InputDecoration(
                              labelText: 'Название',
                            ),
                            textCapitalization: TextCapitalization.sentences,
                            style: theme.textTheme.titleLarge,
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _text,
                            onChanged: _changed,
                            readOnly: _saving,
                            decoration: const InputDecoration(
                              hintText: 'Напишите текст…',
                              alignLabelWithHint: true,
                            ),
                            minLines: constraints.maxHeight < 440 ? 5 : 11,
                            maxLines: constraints.maxHeight < 440 ? 8 : 20,
                            keyboardType: TextInputType.multiline,
                            textCapitalization: TextCapitalization.sentences,
                            style: theme.textTheme.bodyLarge?.copyWith(
                              height: 1.55,
                            ),
                          ),
                          Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: ValueListenableBuilder<TextEditingValue>(
                              valueListenable: _text,
                              builder: (context, value, _) => Wrap(
                                spacing: 4,
                                children: [
                                  TextButton.icon(
                                    onPressed: _saving ? null : _paste,
                                    icon: const Icon(
                                      Icons.content_paste_rounded,
                                      size: 17,
                                    ),
                                    label: const Text('Вставить'),
                                  ),
                                  IconButton(
                                    tooltip: 'Очистить текст',
                                    onPressed: _saving || value.text.isEmpty
                                        ? null
                                        : _clearText,
                                    icon: const Icon(
                                      Icons.backspace_outlined,
                                      size: 19,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 13),
                          AnimatedSize(
                            duration: PaperMotion.of(context),
                            child: Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: ListenableBuilder(
                                listenable: bridge,
                                builder: (context, _) {
                                  final status =
                                      _error ??
                                      (_saving
                                          ? 'Сохранение…'
                                          : bridge.status ==
                                                    CloudStatus.offline &&
                                                _dirty
                                          ? 'Нет соединения · локальный черновик'
                                          : _dirty
                                          ? 'Локальный черновик'
                                          : _current.base != null
                                          ? 'Сохранено в Koofr'
                                          : '');
                                  return Semantics(
                                    liveRegion: true,
                                    child: Text(
                                      status,
                                      style: TextStyle(
                                        color: _error == null
                                            ? theme.colorScheme.onSurfaceVariant
                                            : theme.colorScheme.error,
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                          const SizedBox(height: 15),
                          Wrap(
                            spacing: 10,
                            runSpacing: 9,
                            children: [
                              FilledButton.icon(
                                onPressed:
                                    _saving ||
                                        (!_dirty && _current.base != null)
                                    ? null
                                    : _saveCloud,
                                icon: _saving
                                    ? const SizedBox.square(
                                        dimension: 17,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(Icons.cloud_upload_outlined),
                                label: const Text('Сохранить'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _copy,
                                icon: const Icon(Icons.copy_rounded),
                                label: const Text('Копировать всё'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _export,
                                icon: const Icon(Icons.download_rounded),
                                label: const Text('Скачать TXT'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
