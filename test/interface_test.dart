import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:solune_bridge/main.dart';
import 'package:solune_bridge/src/bridge.dart';
import 'package:solune_bridge/src/cards.dart';
import 'package:solune_bridge/src/local_store.dart';
import 'package:solune_bridge/src/model.dart';
import 'package:solune_bridge/src/paper.dart';
import 'package:solune_bridge/src/photo_editor.dart';
import 'package:solune_bridge/src/platform_files.dart';

class InterfaceBridge extends Bridge {
  InterfaceBridge({required bool connected})
    : super(LocalStore(Directory.current)) {
    account = connected
        ? const Account('widget@example.test', 'test-only')
        : null;
    status = CloudStatus.connected;
  }
  @override
  bool get loading => false;
  int clears = 0;
  int deletes = 0;

  @override
  Future<void> delete(Entry entry) async {
    deletes++;
    entries = entries.where((item) => item.id != entry.id).toList();
    notifyListeners();
  }

  @override
  Future<void> setPersonal(String key, Object? value) async {
    personal[key] = value;
    notifyListeners();
  }

  @override
  Future<List<String>> clear() async {
    clears++;
    return [];
  }

  @override
  Future<void> saveDraft(Draft draft) async {
    drafts = [draft];
    notifyListeners();
  }

  @override
  Future<Entry> saveText(Draft draft) async {
    final now = DateTime.now();
    return Entry(
      id: newId(),
      revision: newId(),
      epoch: newId(),
      name: draft.name,
      kind: EntryKind.text,
      created: now,
      modified: now,
      device: 'Windows',
      body: draft.body,
    );
  }
}

class DragTestBridge extends InterfaceBridge {
  DragTestBridge() : super(connected: true);

  File? restoredFile;
  Completer<File> downloadResult = Completer<File>();
  int dragRequests = 0;

  @override
  Future<File?> cachedFile(Entry entry, {bool verifyContents = true}) async {
    final file = restoredFile;
    if (file != null) sessionDownloads[entry.blob!] = file;
    return file;
  }

  @override
  Future<File> ensureDownloaded(Entry entry, {bool verifyContents = true}) {
    dragRequests++;
    return downloadResult.future;
  }
}

void main() {
  final fileEntry = Entry(
    id: 'file-id',
    revision: 'file-revision',
    epoch: 'epoch',
    name: 'Документ.pdf',
    kind: EntryKind.file,
    created: DateTime(2026),
    modified: DateTime(2026),
    device: 'Windows',
    blob: 'file-blob',
  );

  Widget fileCard(
    Bridge bridge,
    TargetPlatform platform, {
    VoidCallback? onOpen,
    ValueChanged<EntryAction>? onAction,
  }) => MaterialApp(
    theme: paperTheme(
      Brightness.light,
      20,
      MotionSpeed.fast,
    ).copyWith(platform: platform),
    home: Scaffold(
      body: EntryCard(
        bridge: bridge,
        entry: fileEntry,
        onOpen: onOpen ?? () {},
        onAction: onAction ?? (_) {},
      ),
    ),
  );

  setUp(() {
    for (final name in ['window_manager', 'desktop_drop']) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), (_) async => null);
    }
  });

  testWidgets(
    'Windows starts a file drag on motion and resumes only while held',
    (tester) async {
      final bridge = DragTestBridge();
      addTearDown(bridge.dispose);
      final calls = <MethodCall>[];
      const channel = MethodChannel('app.solune.bridge/drag');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      var opens = 0;
      await tester.pumpWidget(
        fileCard(bridge, TargetPlatform.windows, onOpen: () => opens++),
      );
      final start = tester.getCenter(find.text(fileEntry.name));
      final mouse = await tester.startGesture(
        start,
        kind: ui.PointerDeviceKind.mouse,
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(bridge.dragRequests, 0);

      await mouse.moveBy(const Offset(36, 0));
      await tester.pump();
      expect(bridge.dragRequests, 1);
      await mouse.up();
      final file = File(fileEntry.name);
      bridge.downloadResult.complete(file);
      await tester.pump();
      expect(calls, isEmpty);
      expect(opens, 0);

      bridge.downloadResult = Completer<File>();
      final held = await tester.startGesture(
        start,
        kind: ui.PointerDeviceKind.mouse,
      );
      await held.moveBy(const Offset(36, 0));
      await tester.pump();
      bridge.downloadResult.complete(file);
      await tester.pump();
      expect(calls.single.method, 'file');
      expect(calls.single.arguments, file.absolute.path);
      await held.up();
      expect(opens, 0);
    },
  );

  testWidgets('restored downloads show the shortcut for each platform', (
    tester,
  ) async {
    final bridge = DragTestBridge();
    addTearDown(bridge.dispose);
    final actions = <EntryAction>[];
    await tester.pumpWidget(
      fileCard(bridge, TargetPlatform.windows, onAction: actions.add),
    );
    expect(find.byTooltip('Показать в Проводнике'), findsNothing);
    expect(find.byTooltip('Поделиться файлом'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    bridge.restoredFile = File(fileEntry.name);
    await tester.pumpWidget(
      fileCard(bridge, TargetPlatform.windows, onAction: actions.add),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Показать в Проводнике'));
    expect(find.byTooltip('Поделиться файлом'), findsNothing);

    await tester.pumpWidget(
      fileCard(bridge, TargetPlatform.android, onAction: actions.add),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Поделиться файлом'));
    expect(find.byTooltip('Показать в Проводнике'), findsNothing);
    expect(actions, [EntryAction.reveal, EntryAction.share]);
  });

  test(
    'quick TXT export preserves Unicode and creates a unique filename',
    () async {
      final downloads = await Directory.systemTemp.createTemp('solune-txt-');
      addTearDown(() => downloads.delete(recursive: true));
      const body = 'Привет 🌉\n  Второй абзац';
      expect(await PlatformFiles.saveText('Заметка', body, downloads), isTrue);
      expect(
        await PlatformFiles.saveText('Заметка', 'Другой текст', downloads),
        isTrue,
      );
      expect(await File('${downloads.path}/Заметка.txt').readAsString(), body);
      expect(
        await File('${downloads.path}/Заметка (1).txt').readAsString(),
        'Другой текст',
      );
    },
  );

  testWidgets('connection layout and validation at narrow and wide sizes', (
    tester,
  ) async {
    final bridge = InterfaceBridge(connected: false);
    addTearDown(bridge.dispose);
    await tester.binding.setSurfaceSize(const Size(365, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(SoluneApp(bridge));
    await tester.pumpAndSettle();
    expect(find.text('Подключение к Koofr'), findsOneWidget);
    await tester.ensureVisible(find.text('Подключиться'));
    await tester.tap(find.text('Подключиться'));
    await tester.pumpAndSettle();
    expect(find.text('Проверьте адрес электронной почты.'), findsOneWidget);
    await tester.binding.setSurfaceSize(const Size(1120, 760));
    await tester.pumpAndSettle();
    expect(find.text('Файлы и тексты\nна Windows и Android'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('light, dark and system text contrast and four motion speeds', (
    tester,
  ) async {
    final bridge = InterfaceBridge(connected: false);
    addTearDown(bridge.dispose);
    tester.binding.platformDispatcher.platformBrightnessTestValue =
        Brightness.dark;
    addTearDown(
      tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
    );
    await tester.pumpWidget(SoluneApp(bridge));
    final title = find.text('Подключение к Koofr');
    for (final mode in ['light', 'dark', 'system']) {
      await bridge.setPersonal('theme', mode);
      await tester.pumpAndSettle();
      final foreground = tester
          .widget<Text>(title)
          .style!
          .color!
          .computeLuminance();
      final theme = Theme.of(tester.element(title));
      final light = mode == 'light';
      expect(
        theme.scaffoldBackgroundColor,
        Color(light ? 0xfff9f9f7 : 0xff151515),
      );
      expect(
        theme.extension<PaperColors>()!.panel,
        Color(light ? 0xfffefefe : 0xff20201f),
      );
      final button = theme.filledButtonTheme.style!;
      final buttonBackground = button.backgroundColor!.resolve({})!;
      final buttonForeground = button.foregroundColor!.resolve({})!;
      expect(buttonBackground, const Color(0xffd97757));
      expect(
        (buttonBackground.computeLuminance() + .05) /
            (buttonForeground.computeLuminance() + .05),
        greaterThan(4.5),
      );
      final background = theme.scaffoldBackgroundColor.computeLuminance();
      final contrast = (foreground > background)
          ? (foreground + .05) / (background + .05)
          : (background + .05) / (foreground + .05);
      expect(contrast, greaterThan(4.5));
    }
    for (final speed in MotionSpeed.values) {
      await bridge.setPersonal('motion', speed.name);
      await tester.pumpAndSettle();
      expect(PaperMotion.of(tester.element(title)).inMilliseconds, speed.ms);
    }
  });

  testWidgets('recent list grows and collapses, history searches Cyrillic', (
    tester,
  ) async {
    final bridge = InterfaceBridge(connected: true);
    addTearDown(bridge.dispose);
    await tester.binding.setSurfaceSize(const Size(1060, 950));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    bridge.entries = List.generate(6, (i) {
      final day = DateTime(2026, 11, 18 - i);
      return Entry(
        id: newId(),
        revision: newId(),
        epoch: newId(),
        name: 'Заметка ${i + 1}',
        kind: EntryKind.text,
        created: day,
        modified: day,
        body: 'Текст ${i + 1}',
        device: 'Windows',
      );
    });
    await tester.pumpWidget(SoluneApp(bridge));
    await tester.pumpAndSettle();
    expect(find.text('Показать больше'), findsOneWidget);
    expect(find.text('Заметка 5').hitTestable(), findsNothing);
    await tester.tap(find.text('Показать больше'));
    await tester.pumpAndSettle();
    expect(find.text('Заметка 5').hitTestable(), findsOneWidget);
    await tester.ensureVisible(find.text('Показать меньше'));
    await tester.tap(find.text('Показать меньше'));
    await tester.pumpAndSettle();
    expect(find.text('Заметка 5').hitTestable(), findsNothing);
    await tester.tap(find.text('История').hitTestable().first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).hitTestable(), 'ЗАМЕТКА 2');
    await tester.pumpAndSettle();
    expect(find.text('Заметка 2').hitTestable(), findsOneWidget);
    expect(find.text('Заметка 1').hitTestable(), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'home copies full text, hides previews and confirms deletion in the menu',
    (tester) async {
      final bridge = InterfaceBridge(connected: true);
      addTearDown(bridge.dispose);
      await tester.binding.setSurfaceSize(const Size(1060, 950));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const body = 'Строка 1 🌉\n  Строка 2';
      final now = DateTime(2026, 11, 18);
      bridge.entries = [
        Entry(
          id: newId(),
          revision: newId(),
          epoch: newId(),
          name: 'Запись',
          kind: EntryKind.text,
          created: now,
          modified: now,
          device: 'Android',
          body: body,
        ),
      ];
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      await tester.pumpWidget(SoluneApp(bridge));
      await tester.pumpAndSettle();
      final download = find.byTooltip('Скачать TXT').hitTestable();
      expect(download, findsOneWidget);
      expect(tester.getSize(download).shortestSide, greaterThanOrEqualTo(48));
      await tester.tap(find.byTooltip('Копировать текст').hitTestable());
      await tester.pumpAndSettle();
      expect(copied, body);
      expect(find.text('Строка 1 🌉 Строка 2').hitTestable(), findsOneWidget);
      await bridge.setPersonal('showTextPreview', false);
      await tester.pumpAndSettle();
      expect(find.text('Строка 1 🌉 Строка 2'), findsNothing);

      await tester.tap(find.byTooltip('Действия с записью').hitTestable());
      await tester.pumpAndSettle();
      final menu = find.byType(PopupMenuItem<EntryAction>).first;
      expect(tester.getSize(menu).width, lessThan(300));
      await tester.tap(find.text('Удалить').hitTestable());
      await tester.pumpAndSettle();
      expect(bridge.deletes, 0);
      await tester.tap(find.text('Нажмите ещё раз').hitTestable());
      await tester.pump();
      expect(bridge.deletes, 1);
      await tester.pumpAndSettle();
      expect(find.text('Запись'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('settings reopen collapsed and hide refresh in smart mode', (
    tester,
  ) async {
    final bridge = InterfaceBridge(connected: true);
    bridge.personal['startTab'] = 2;
    addTearDown(bridge.dispose);
    await tester.binding.setSurfaceSize(const Size(960, 940));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(SoluneApp(bridge));
    await tester.pumpAndSettle();
    expect(find.text('Тема'), findsNothing);
    expect(find.byTooltip('Обновить'), findsNothing);
    final status = tester.getRect(find.text('Koofr'));
    expect(status.right, greaterThan(900));
    await tester.tap(find.text('Личные'));
    await tester.pumpAndSettle();
    expect(find.text('Тема'), findsOneWidget);
    expect(find.byIcon(Icons.unfold_more_rounded), findsNothing);
    await tester.tap(find.text('Поведение'));
    await tester.pumpAndSettle();
    expect(find.text('Возвращаться на главную после отправки'), findsOneWidget);
    await bridge.setPersonal('syncSeconds', 15);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Обновить'), findsOneWidget);
    await tester.tap(find.text('Главная').hitTestable().first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Настройки').hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('Тема'), findsNothing);
  });

  testWidgets('sending text closes the editor only when enabled', (
    tester,
  ) async {
    final bridge = InterfaceBridge(connected: true);
    bridge.personal['returnHomeAfterSend'] = false;
    addTearDown(bridge.dispose);
    await tester.binding.setSurfaceSize(const Size(960, 940));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(SoluneApp(bridge));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Создать текст').hitTestable());
    await tester.pumpAndSettle();
    final body = find.byType(TextField).last;
    final save = find.text('Сохранить');
    await tester.enterText(body, 'Первое сохранение');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('Редактор текста'), findsOneWidget);
    await bridge.setPersonal('returnHomeAfterSend', true);
    await tester.enterText(body, 'Второе сохранение');
    await tester.pump();
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('Редактор текста'), findsNothing);
    expect(find.text('Создать текст').hitTestable(), findsOneWidget);
  });

  testWidgets('editor preserves a Unicode draft when leaving', (tester) async {
    final bridge = InterfaceBridge(connected: true);
    addTearDown(bridge.dispose);
    await tester.pumpWidget(SoluneApp(bridge));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Создать текст').hitTestable());
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Солунь · Україна 🌉');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(bridge.drafts.single.body, 'Солунь · Україна 🌉');
    expect(find.text('Черновики на устройстве · 1'), findsOneWidget);
  });

  testWidgets('editor pastes full clipboard text and clears only the body', (
    tester,
  ) async {
    final bridge = InterfaceBridge(connected: true);
    addTearDown(bridge.dispose);
    final messenger = tester.binding.defaultBinaryMessenger;
    const clipboard = '  Первая строка 🌉\nВторая строка\n';
    String? contents = clipboard;
    messenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData' && contents != null
          ? {'text': contents}
          : null,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(SoluneApp(bridge));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Создать текст').hitTestable());
    await tester.pumpAndSettle();
    final title = find.byType(TextField).first;
    final body = find.byType(TextField).last;
    await tester.enterText(title, 'Название');
    await tester.enterText(body, 'Старый текст');
    final insert = find.text('Вставить');
    await tester.ensureVisible(insert);
    await tester.tap(insert);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(body).controller!.text, clipboard);

    contents = null;
    await tester.tap(insert);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(body).controller!.text, clipboard);
    await tester.tap(find.byTooltip('Очистить текст'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(body).controller!.text, isEmpty);
    expect(tester.widget<TextField>(title).controller!.text, 'Название');
    expect(bridge.drafts.single.body, isEmpty);
  });

  testWidgets('photo editor crops and returns a renamed PNG', (tester) async {
    late Directory temp;
    late File source;
    await tester.runAsync(() async {
      temp = await Directory.systemTemp.createTemp('solune-photo-test-');
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(Colors.blue, BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(100, 80);
      final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      source = await File('${temp.path}/original.png')
          .writeAsBytes(data.buffer.asUint8List());
      image.dispose();
      picture.dispose();
    });
    addTearDown(() async {
      await source.delete();
      await temp.delete();
    });
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(pathProvider, (_) async => temp.path);
    addTearDown(() => messenger.setMockMethodCallHandler(pathProvider, null));

    PreparedPhoto? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await Navigator.of(context).push<PreparedPhoto>(
                    MaterialPageRoute(
                      builder: (_) => PhotoEditorPage(source, 'original.png'),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            );
          },
        ),
      ),
    );
    await tester.runAsync(() async {
      await tester.tap(find.text('Open'));
      for (
        var attempt = 0;
        attempt < 60 && find.byType(RawImage).evaluate().isEmpty;
        attempt++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    await tester.tap(find.text('Обрезать'));
    await tester.pumpAndSettle();
    expect(find.text('Готово'), findsOneWidget);
    final preview = find.byType(RawImage);
    await tester.dragFrom(
      tester.getTopLeft(preview) + const Offset(6, 6),
      const Offset(48, 42),
    );
    await tester.pumpAndSettle();
    expect(find.text('Сбросить кадрирование'), findsOneWidget);
    await tester.tap(find.text('Готово'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Моё фото');
    final send = find.text('Отправить');
    await tester.ensureVisible(send);
    await tester.runAsync(() async {
      await tester.tap(send);
      for (var attempt = 0; attempt < 60 && result == null; attempt++) {
        await tester.pump(const Duration(milliseconds: 16));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(
      result?.name,
      'Моё фото.png',
      reason: tester
          .widgetList<Text>(find.byType(Text))
          .map((item) => item.data)
          .join(' · '),
    );
    expect(result?.temporary, isTrue);
    final output = result!.file;
    addTearDown(() async {
      await output.delete();
      await output.parent.delete();
    });
    await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(await output.readAsBytes());
      final image = (await codec.getNextFrame()).image;
      expect(image.width, lessThan(100));
      expect(image.height, lessThan(80));
      image.dispose();
      codec.dispose();
    });
  });

  testWidgets(
    'cleanup requires the displayed three-digit code and can be cancelled',
    (tester) async {
      final bridge = InterfaceBridge(connected: true);
      bridge.personal['startTab'] = 2;
      addTearDown(bridge.dispose);
      await tester.binding.setSurfaceSize(const Size(900, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(SoluneApp(bridge));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Общие').hitTestable());
      await tester.pumpAndSettle();
      final clear = find.text('Очистить все файлы и историю');
      await tester.ensureVisible(clear);
      await tester.pumpAndSettle();
      await tester.tap(clear);
      await tester.pumpAndSettle();
      final button = find.widgetWithText(FilledButton, 'Удалить всё');
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      await tester.enterText(find.byType(TextField).hitTestable(), '00');
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();
      expect(bridge.clears, 0);
      await tester.ensureVisible(clear);
      await tester.pumpAndSettle();
      await tester.tap(clear);
      await tester.pumpAndSettle();
      final code = tester
          .widget<Text>(find.textContaining('Введите код'))
          .data!
          .split(' ')
          .last;
      expect(int.parse(code), inInclusiveRange(100, 999));
      await tester.enterText(find.byType(TextField).hitTestable(), code);
      await tester.pump();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(bridge.clears, 1);
    },
  );
}
