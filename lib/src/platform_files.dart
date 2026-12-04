import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'model.dart';

class PlatformFiles {
  static const channel = MethodChannel('app.solune.bridge/files');
  static const photoExtensions = [
    'jpg',
    'jpeg',
    'png',
    'webp',
    'gif',
    'bmp',
    'avif',
    'heic',
    'heif',
  ];

  static bool isPhoto(String name) => photoExtensions.contains(
    p.extension(name).toLowerCase().replaceFirst('.', ''),
  );

  static String mime(String name) =>
      lookupMimeType(name) ?? 'application/octet-stream';

  static Future<List<(File, String)>> pickAndroidPhotos() async {
    final photos = await channel.invokeListMethod<Map>('pickPhotos');
    return [
      for (final photo in photos ?? const <Map>[])
        (File(photo['path'] as String), photo['name'] as String),
    ];
  }

  static Future<void> open(File file) async {
    if (Platform.isAndroid) {
      await _android('open', file);
    } else if (!await launchUrl(Uri.file(file.path))) {
      throw const BridgeError(
        'Windows не нашла приложение для этого типа файла.',
      );
    }
  }

  static Future<void> share(File file) async {
    if (Platform.isAndroid) {
      await _android('share', file);
    } else {
      await SharePlus.instance.share(
        ShareParams(files: [XFile(file.path, mimeType: mime(file.path))]),
      );
    }
  }

  static Future<void> reveal(File file) async {
    try {
      await channel.invokeMethod<void>('reveal', file.absolute.path);
    } on PlatformException {
      throw const BridgeError('Не удалось показать файл в Проводнике.');
    }
  }

  static Future<bool> export(File file, {bool standard = false}) async {
    if (Platform.isAndroid) {
      return await _android(standard ? 'downloads' : 'export', file) == true;
    }
    final location = await getSaveLocation(
      suggestedName: p.basename(file.path),
    );
    if (location == null) return false;
    if (!p.equals(location.path, file.path)) await file.copy(location.path);
    return true;
  }

  static Future<bool> savePhoto(File file, Directory? folder) async {
    if (Platform.isAndroid) return await _android('gallery', file) == true;
    if (folder == null) return false;
    if (!p.equals(file.absolute.parent.path, folder.absolute.path)) {
      await saveFile(file, folder);
    }
    return true;
  }

  static Future<File> saveFile(
    File source,
    Directory folder, {
    String? name,
    bool move = false,
  }) async {
    final destination = await _reserve(folder, name ?? p.basename(source.path));
    try {
      return move
          ? await source.rename(destination.path)
          : await source.copy(destination.path);
    } catch (_) {
      if (await destination.exists()) await destination.delete();
      rethrow;
    }
  }

  static Future<File> makeText(String title, String body) async {
    final name = _textName(title);
    final temp = await getTemporaryDirectory();
    final directory = await Directory(p.join(temp.path, 'exports', newId()))
        .create(recursive: true);
    return File(p.join(directory.path, name)).writeAsString(body, flush: true);
  }

  static String _textName(String title) {
    final name = validateName(title);
    return name.toLowerCase().endsWith('.txt') ? name : '$name.txt';
  }

  static Future<bool> saveText(
    String title,
    String body,
    Directory? folder,
  ) async {
    if (folder == null) {
      final file = await makeText(title, body);
      try {
        return await export(file, standard: true);
      } finally {
        await file.parent.delete(recursive: true);
      }
    }
    final file = await _reserve(folder, _textName(title));
    try {
      await file.writeAsString(body, flush: true);
      return true;
    } catch (_) {
      await file.delete();
      rethrow;
    }
  }

  static Future<File> _reserve(Directory folder, String name) async {
    await folder.create(recursive: true);
    final suffix = p.extension(name);
    for (var index = 0; ; index++) {
      final candidate = index == 0
          ? name
          : '${p.basenameWithoutExtension(name)} ($index)$suffix';
      final file = File(p.join(folder.path, candidate));
      try {
        return await file.create(exclusive: true);
      } on PathExistsException {
        continue;
      }
    }
  }

  static Future<Object?> _android(String method, File file) async {
    try {
      return await channel.invokeMethod<Object>(method, {
        'path': file.path,
        'mime': mime(file.path),
      });
    } on PlatformException catch (error) {
      throw BridgeError(
        error.message ?? 'Не удалось выполнить действие с файлом.',
      );
    }
  }
}
