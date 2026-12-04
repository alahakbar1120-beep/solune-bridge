import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'model.dart';

class LocalStore {
  LocalStore(this.root);
  final Directory root;
  final _secrets = const FlutterSecureStorage();
  final Map<String, Future<void>> _writes = {};
  static const _accountKey = 'solune_bridge_account_v1';

  static Future<LocalStore> open() async =>
      LocalStore(await getApplicationSupportDirectory());

  Future<Account?> readAccount() async {
    final encoded = await _secrets.read(key: _accountKey);
    if (encoded == null) return null;
    final value = jsonDecode(encoded) as Map<String, dynamic>;
    return Account(value['email'] as String, value['password'] as String);
  }

  Future<void> saveAccount(Account account) => _secrets.write(
    key: _accountKey,
    value: jsonEncode({'email': account.email, 'password': account.password}),
  );

  Future<void> removeAccount() => _secrets.delete(key: _accountKey);

  Future<Map<String, dynamic>> personal() => _read('personal.json');
  Future<void> savePersonal(Map<String, dynamic> value) =>
      _write('personal.json', value);
  Future<Map<String, dynamic>> cloud(Account account) =>
      _read('${_key(account)}/cloud.json');
  Future<void> saveCloud(Account account, Map<String, dynamic> value) =>
      _write('${_key(account)}/cloud.json', value);

  Future<Draft?> readDraft(Account account, String id) async {
    if (!idPattern.hasMatch(id)) return null;
    final value = await _read('${_key(account)}/drafts/$id.json');
    return value.isEmpty ? null : Draft.fromJson(value);
  }

  Future<List<Draft>> drafts(Account account) async {
    final directory = Directory(p.join(root.path, _key(account), 'drafts'));
    if (!await directory.exists()) return [];
    final result = <Draft>[];
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File || p.extension(entity.path) != '.json') continue;
      try {
        final draft = await readDraft(
          account,
          p.basenameWithoutExtension(entity.path),
        );
        if (draft != null) result.add(draft);
      } on FormatException {
        // Keep unreadable drafts on disk.
      } on TypeError {
        // Keep unreadable drafts on disk.
      }
    }
    return result;
  }

  Future<void> saveDraft(Account account, Draft draft) =>
      _write('${_key(account)}/drafts/${draft.id}.json', draft.toJson());

  Future<void> removeDraft(Account account, String id) {
    final relative = '${_key(account)}/drafts/$id.json';
    return _queue(relative, () async {
      final file = File(p.join(root.path, relative));
      if (await file.exists()) await file.delete();
    });
  }

  Future<Directory> downloads(String? preferred) async {
    if (Platform.isWindows) {
      if (preferred != null) return Directory(preferred);
      final standard = await getDownloadsDirectory();
      if (standard != null) return standard;
    }
    return Directory(p.join(root.path, 'downloads'));
  }

  File partialDownload(Account account, Entry entry, Directory folder) => File(
    p.join(
      folder.path,
      '.solune-partial',
      _key(account),
      '${entry.blob}-${entry.sha256}.part',
    ),
  );

  Future<File?> knownDownload(
    Account account,
    Entry entry, {
    bool verifyContents = true,
  }) async {
    final item = await _read('${_key(account)}/downloads/${entry.blob}.json');
    final path = item['path'];
    if (path is! String) return null;
    try {
      final file = File(path);
      if (await file.length() != entry.size) return null;
      if (!verifyContents) return file;
      final digest = await sha256.bind(file.openRead()).first;
      return digest.toString() == entry.sha256 ? file : null;
    } on FileSystemException {
      return null;
    }
  }

  Future<bool> hasDownloadRecord(Account account, Entry entry) =>
      File(p.join(root.path, _key(account), 'downloads', '${entry.blob}.json'))
          .exists();

  Future<void> recordDownload(Account account, Entry entry, File file) =>
      _write('${_key(account)}/downloads/${entry.blob}.json', {
        'path': file.path,
      });

  String _pendingUploadPath(Account account, File source) {
    final pathId = sha256.convert(utf8.encode(source.absolute.path));
    return '${_key(account)}/uploads/$pathId.json';
  }

  Future<Map<String, dynamic>> pendingUpload(Account account, File source) =>
      _read(_pendingUploadPath(account, source));

  Future<void> savePendingUpload(
    Account account,
    File source,
    Map<String, dynamic> data,
  ) => _write(_pendingUploadPath(account, source), data);

  Future<void> removePendingUpload(Account account, File source) {
    final relative = _pendingUploadPath(account, source);
    return _queue(relative, () async {
      final file = File(p.join(root.path, relative));
      if (await file.exists()) await file.delete();
    });
  }

  String _key(Account account) =>
      sha256.convert(utf8.encode(account.email.toLowerCase())).toString();

  Future<Map<String, dynamic>> _read(String relative) async {
    final file = File(p.join(root.path, relative));
    try {
      if (await file.exists()) {
        return jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      }
    } on FileSystemException {
      return {};
    } on FormatException {
      return {};
    } on TypeError {
      return {};
    }
    return {};
  }

  Future<void> _write(String relative, Map<String, dynamic> data) =>
      _queue(relative, () async {
        final file = File(p.join(root.path, relative));
        await file.parent.create(recursive: true);
        final temporary = File('${file.path}.${newId()}.tmp');
        try {
          await temporary.writeAsString(jsonEncode(data), flush: true);
          await temporary.rename(file.path);
        } finally {
          if (await temporary.exists()) await temporary.delete();
        }
      });

  Future<void> _queue(String relative, Future<void> Function() write) async {
    final previous = _writes[relative] ?? Future<void>.value();
    final next = previous.then((_) => write(), onError: (_, _) => write());
    _writes[relative] = next;
    try {
      await next;
    } finally {
      if (identical(_writes[relative], next)) _writes.remove(relative);
    }
  }
}
