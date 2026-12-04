import 'dart:io';
import 'dart:math';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'bridge.dart';
import 'model.dart';
import 'paper.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage(this.bridge, this.notice, {super.key});
  final Bridge bridge;
  final void Function(String) notice;
  static const _libraryViews = {
    'list': 'Список',
    'large': 'Крупные карточки',
    'compact': 'Компактный список',
    'grid': 'Сетка',
  };

  Future<void> _action(Future<void> Function() run) async {
    try {
      await run();
    } catch (error) {
      notice(errorLabel(error));
    }
  }

  Future<void> _quota(BuildContext context) async {
    final future = bridge.quota();
    await paperDialog<void>(
      context,
      (context) => AlertDialog(
        title: const Text('Облачное хранилище'),
        content: FutureBuilder<(int?, int?)>(
          future: future,
          builder: (context, snapshot) {
            final quota = snapshot.data;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Файлы Solune Bridge · ${bytesLabel(bridge.usedBytes)}'),
                const SizedBox(height: 10),
                if (snapshot.connectionState == ConnectionState.waiting)
                  const LinearProgressIndicator(
                    semanticsLabel: 'Проверка места в Koofr',
                  )
                else if (quota != null &&
                    (quota.$1 != null || quota.$2 != null)) ...[
                  if (quota.$1 != null)
                    Text('Занято в Koofr · ${bytesLabel(quota.$1!)}'),
                  if (quota.$2 != null)
                    Text('Свободно в Koofr · ${bytesLabel(quota.$2!)}'),
                ] else
                  Text(
                    snapshot.hasError
                        ? errorLabel(snapshot.error!)
                        : 'Koofr не передал данные о квоте.',
                  ),
              ],
            );
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Закрыть'),
          ),
        ],
      ),
    );
  }

  Future<void> _clear(BuildContext context) async {
    final confirmed = await paperDialog<bool>(
      context,
      (_) => const _ClearDialog(),
    );
    if (confirmed != true) return;
    await _action(() async {
      final failed = await bridge.clear();
      if (failed.isEmpty) {
        notice('Облачные файлы, тексты и история удалены.');
      } else if (context.mounted) {
        await paperDialog<void>(
          context,
          (context) => AlertDialog(
            title: const Text('Очистка завершилась частично'),
            content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                child: Text(
                  'Koofr не удалил ${failed.length} записей. Запустите очистку снова.\n\n'
                  '${failed.join('\n')}',
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Закрыть'),
              ),
            ],
          ),
        );
      }
    });
  }

  Future<void> _disconnect(BuildContext context, bool change) async {
    final confirmed = await paperDialog<bool>(
      context,
      (context) => AlertDialog(
        title: Text(change ? 'Сменить аккаунт?' : 'Отключить Koofr?'),
        content: Text(
          change
              ? 'У другого аккаунта свои файлы и тексты. Данные текущего аккаунта останутся в Koofr.'
              : 'Учётные данные будут удалены с этого устройства. Файлы в Koofr останутся доступны.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(change ? 'Сменить аккаунт' : 'Отключить'),
          ),
        ],
      ),
    );
    if (confirmed == true) await _action(bridge.disconnect);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final policy = bridge.policy;
    final personal = bridge.personal;
    final blocked = bridge.busy || bridge.status != CloudStatus.connected;
    const themeLabels = {
      'system': 'Системная',
      'light': 'Светлая',
      'dark': 'Тёмная',
    };
    const durationLabels = {
      0: 'Никогда',
      1: '1 день',
      3: '3 дня',
      7: '7 дней',
      30: '30 дней',
      90: '90 дней',
    };
    return ListView(
      padding: const EdgeInsets.fromLTRB(4, 6, 4, 30),
      children: [
        Text('Настройки', style: theme.textTheme.headlineLarge),
        const SizedBox(height: 22),
        PaperPanel(
          child: ExpansionTile(
            expansionAnimationStyle: AnimationStyle(
              duration: PaperMotion.of(context),
            ),
            leading: const Icon(Icons.tune_rounded),
            title: const Text('Личные'),
            subtitle: const Text('На этом устройстве'),
            children: [
              _select(
                'Тема',
                personal['theme'] as String? ?? 'system',
                themeLabels,
                (value) => bridge.setPersonal('theme', value),
              ),
              _select(
                'Скорость анимаций',
                personal['motion'] as String? ?? 'fast',
                {
                  for (final speed in MotionSpeed.values)
                    speed.name: speed.label,
                },
                (value) => bridge.setPersonal('motion', value),
              ),
              ExpansionTile(
                expansionAnimationStyle: AnimationStyle(
                  duration: PaperMotion.of(context),
                ),
                title: const Text('Интерфейс и история'),
                children: [
                  _select(
                    'Размер элементов',
                    personal['elementSize'] as String? ?? 'standard',
                    const {'standard': 'Обычный', 'large': 'Крупный'},
                    (value) => bridge.setPersonal('elementSize', value),
                  ),
                  _select(
                    'Размер текста',
                    (personal['textScale'] as num?)?.toDouble() ?? 1.0,
                    {.9: 'Меньше', 1.0: 'Обычный', 1.13: 'Крупнее'},
                    (value) => bridge.setPersonal('textScale', value),
                  ),
                  _select(
                    'Скругления',
                    (personal['radius'] as num?)?.toInt() ?? 20,
                    const {12: 'Умеренные', 20: 'Мягкие', 28: 'Большие'},
                    (value) => bridge.setPersonal('radius', value),
                  ),
                  _switch('Компактность', 'compact', fallback: false),
                  _select(
                    'Вид главной',
                    personal['homeView'] as String? ?? 'list',
                    _libraryViews,
                    (value) => bridge.setPersonal('homeView', value),
                  ),
                  _select(
                    'Вид истории',
                    personal['historyView'] as String? ?? 'list',
                    _libraryViews,
                    (value) => bridge.setPersonal('historyView', value),
                  ),
                  _select(
                    'Сортировка по умолчанию',
                    personal['sort'] as String? ?? 'new',
                    const {
                      'new': 'Сначала новые',
                      'old': 'Сначала старые',
                      'name': 'По названию',
                      'size': 'По размеру',
                    },
                    (value) => bridge.setPersonal('sort', value),
                  ),
                  _switch('Показывать даты', 'showDate'),
                  _switch('Показывать размер файлов', 'showSize'),
                  _switch('Группировать по дням', 'groupDays', fallback: false),
                  _switch('Показывать миниатюры', 'thumbnails'),
                  _switch('Показывать превью текстов', 'showTextPreview'),
                ],
              ),
              ExpansionTile(
                expansionAnimationStyle: AnimationStyle(
                  duration: PaperMotion.of(context),
                ),
                title: const Text('Поведение'),
                children: [
                  _switch(
                    'Возвращаться на главную после отправки',
                    'returnHomeAfterSend',
                  ),
                  _select('Автообновление передач', bridge.syncSeconds, const {
                    Bridge.smartSync: 'Умное',
                    0: 'Выключено',
                    15: 'Каждые 15 секунд',
                    30: 'Каждые 30 секунд',
                    60: 'Каждую минуту',
                    120: 'Каждые 2 минуты',
                  }, (value) => bridge.setPersonal('syncSeconds', value)),
                  _select(
                    'Начальная вкладка',
                    personal['startTab'] as int? ?? 0,
                    const {0: 'Главная', 1: 'История', 2: 'Настройки'},
                    (value) => bridge.setPersonal('startTab', value),
                  ),
                  _switch(
                    'Открывать последнюю вкладку',
                    'restoreTab',
                    fallback: false,
                  ),
                  if (Platform.isWindows) ...[
                    _folder('Общая папка загрузки', 'downloadFolder'),
                    _folder('Папка для фото', 'photoFolder'),
                    _folder('Папка для TXT', 'textFolder'),
                    _folder('Папка для остальных файлов', 'fileFolder'),
                  ],
                  _switch('Звуки интерфейса', 'sound', fallback: false),
                  if (Platform.isAndroid)
                    _switch('Вибрация', 'haptics', fallback: false),
                  _switch('Внутренние уведомления', 'notifications'),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        PaperPanel(
          child: ExpansionTile(
            expansionAnimationStyle: AnimationStyle(
              duration: PaperMotion.of(context),
            ),
            leading: const Icon(Icons.cloud_outlined),
            title: const Text('Общие'),
            subtitle: const Text('Синхронизируются через Koofr'),
            children: [
              _select(
                'Автоудаление файлов',
                policy.fileDays,
                durationLabels,
                (value) => bridge.changePolicy('fileDays', value),
                enabled: !blocked,
              ),
              _select(
                'Срок хранения истории',
                policy.historyDays,
                const {0: 'Никогда', 30: '30 дней', 90: '90 дней'},
                (value) => bridge.changePolicy('historyDays', value),
                enabled: !blocked,
              ),
              SwitchListTile(
                title: const Text('Автоочистка'),
                value: policy.cleanup,
                onChanged: blocked
                    ? null
                    : (value) =>
                          _action(() => bridge.changePolicy('cleanup', value)),
              ),
              _select(
                'Хранение текстов',
                policy.expireTexts,
                const {false: 'До ручного удаления', true: 'По сроку истории'},
                (value) => bridge.changePolicy('expireTexts', value),
                enabled: !blocked,
              ),
              ListTile(
                title: const Text('Облачное хранилище'),
                subtitle: Text(
                  bridge.status == CloudStatus.connected
                      ? 'Подключено'
                      : 'Нет соединения',
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => _quota(context),
              ),
              ListTile(
                title: Text(
                  'Очистить все файлы и историю',
                  style: TextStyle(color: theme.colorScheme.error),
                ),
                trailing: Icon(
                  Icons.delete_outline_rounded,
                  color: theme.colorScheme.error,
                ),
                enabled: !blocked,
                onTap: () => _clear(context),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        PaperPanel(
          child: ExpansionTile(
            expansionAnimationStyle: AnimationStyle(
              duration: PaperMotion.of(context),
            ),
            leading: const Icon(Icons.person_outline_rounded),
            title: const Text('Аккаунт Koofr'),
            subtitle: Text(bridge.account?.email ?? ''),
            children: [
              ListTile(
                title: const Text('Сменить аккаунт'),
                leading: const Icon(Icons.swap_horiz_rounded),
                enabled: !bridge.busy,
                onTap: () => _disconnect(context, true),
              ),
              ListTile(
                title: const Text('Отключить аккаунт'),
                leading: const Icon(Icons.logout_rounded),
                enabled: !bridge.busy,
                onTap: () => _disconnect(context, false),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _folder(String title, String key) {
    final path = bridge.personal[key] as String?;
    return ListTile(
      title: Text(title),
      subtitle: Text(
        path ?? (key == 'downloadFolder' ? 'Загрузки' : 'Общая папка загрузки'),
      ),
      onTap: () => _action(() async {
        final folder = await getDirectoryPath(initialDirectory: path);
        if (folder != null) await bridge.setPersonal(key, folder);
      }),
      trailing: path == null
          ? const Icon(Icons.folder_open_rounded)
          : IconButton(
              tooltip: 'Сбросить настройку папки',
              onPressed: () => _action(() => bridge.setPersonal(key, null)),
              icon: const Icon(Icons.restart_alt_rounded),
            ),
    );
  }

  Widget _switch(String label, String key, {bool fallback = true}) =>
      SwitchListTile(
        title: Text(label),
        value: bridge.personal[key] as bool? ?? fallback,
        onChanged: (value) => _action(() => bridge.setPersonal(key, value)),
      );

  Widget _select<T>(
    String label,
    T value,
    Map<T, String> values,
    Future<void> Function(T) save, {
    bool enabled = true,
  }) => Builder(
    builder: (context) {
      final selected = values[value] ?? values.values.first;
      return ListTile(
        title: Text(label),
        subtitle: Text(selected),
        enabled: enabled,
        onTap: () async {
          final result = await paperDialog<T>(
            context,
            (context) => SimpleDialog(
              title: Text(label),
              children: [
                for (final item in values.entries)
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(context, item.key),
                    child: Row(
                      children: [
                        Icon(
                          value == item.key
                              ? Icons.radio_button_checked
                              : Icons.radio_button_unchecked,
                        ),
                        const SizedBox(width: 12),
                        Flexible(child: Text(item.value)),
                      ],
                    ),
                  ),
              ],
            ),
          );
          if (result != null && result != value) {
            await _action(() => save(result));
          }
        },
      );
    },
  );
}

class _ClearDialog extends StatefulWidget {
  const _ClearDialog();
  @override
  State<_ClearDialog> createState() => _ClearDialogState();
}

class _ClearDialogState extends State<_ClearDialog> {
  final _code = (100 + Random.secure().nextInt(900)).toString();
  bool _confirmed = false;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('Удалить все данные?'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Файлы, тексты и история Solune Bridge будут удалены из Koofr.',
          ),
          const SizedBox(height: 14),
          Text('Введите код $_code', style: theme.textTheme.titleLarge),
          const SizedBox(height: 10),
          TextField(
            decoration: const InputDecoration(labelText: 'Код подтверждения'),
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(3),
            ],
            onChanged: (value) => setState(() => _confirmed = value == _code),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _confirmed ? () => Navigator.pop(context, true) : null,
          style: FilledButton.styleFrom(
            backgroundColor: theme.colorScheme.error,
            foregroundColor: theme.colorScheme.onError,
          ),
          child: const Text('Удалить всё'),
        ),
      ],
    );
  }
}
