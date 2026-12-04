import 'dart:convert';
import 'dart:math';

final _random = Random.secure();
String newId() => List.generate(
  16,
  (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();

final idPattern = RegExp(r'^[a-f0-9]{32}$');
final digestPattern = RegExp(r'^[a-f0-9]{64}$');

String validateName(String input) {
  final name = input.trim();
  if (name.isEmpty ||
      utf8.encode(name).length > 240 ||
      name == '.' ||
      name == '..' ||
      name.endsWith('.') ||
      RegExp(r'[\x00-\x1f\x7f/\\:*?"<>|]').hasMatch(name) ||
      RegExp(
        r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(?:\.|$)',
        caseSensitive: false,
      ).hasMatch(name)) {
    throw const BridgeError('Введите допустимое имя длиной до 240 байт.');
  }
  return name;
}

class BridgeError implements Exception {
  const BridgeError(this.message, {this.status, this.connection = false});
  final String message;
  final int? status;
  final bool connection;
  bool get retryable =>
      connection || const [408, 429, 500, 502, 503, 504].contains(status);
  @override
  String toString() => message;
}

class Account {
  const Account(this.email, this.password);
  final String email;
  final String password;
}

enum EntryKind { file, text }

const uploadPartSize = 16 * 1024 * 1024;

class Entry {
  const Entry({
    required this.id,
    required this.revision,
    required this.epoch,
    required this.name,
    required this.kind,
    required this.created,
    required this.modified,
    required this.device,
    this.parent,
    this.blob,
    this.sha256,
    this.body,
    this.size = 0,
    this.deleted = false,
    this.chunked = false,
  });

  final String id, revision, epoch, name, device;
  final EntryKind kind;
  final DateTime created, modified;
  final String? parent, blob, sha256, body;
  final int size;
  final bool deleted, chunked;

  Iterable<(String folder, String name)> get payloads sync* {
    if (blob == null) return;
    if (!chunked) {
      yield ('blobs', blob!);
      return;
    }
    for (var offset = 0; offset < size; offset += uploadPartSize) {
      yield ('chunks', uploadPartName(epoch, blob!, offset ~/ uploadPartSize));
    }
  }

  factory Entry.fromJson(Map<String, dynamic> json) {
    final entry = Entry(
      id: json['id'] as String,
      revision: json['revision'] as String,
      epoch: json['epoch'] as String,
      name: validateName(json['name'] as String),
      kind: EntryKind.values.byName(json['kind'] as String),
      created: DateTime.parse(json['created'] as String),
      modified: DateTime.parse(json['modified'] as String),
      device: json['device'] as String,
      parent: json['parent'] as String?,
      blob: json['blob'] as String?,
      sha256: json['sha256'] as String?,
      body: json['body'] as String?,
      size: json['size'] as int,
      deleted: json['deleted'] as bool,
      chunked: json['chunked'] == true,
    );
    if (![
          entry.id,
          entry.revision,
          entry.epoch,
          entry.parent,
          entry.blob,
        ].whereType<String>().every(idPattern.hasMatch) ||
        entry.size < 0 ||
        (entry.chunked &&
            (entry.kind != EntryKind.file || entry.size <= uploadPartSize)) ||
        (!entry.deleted &&
            entry.kind == EntryKind.file &&
            (entry.blob == null ||
                !digestPattern.hasMatch(entry.sha256 ?? ''))) ||
        (!entry.deleted &&
            entry.kind == EntryKind.text &&
            entry.body == null)) {
      throw const FormatException('Invalid entry');
    }
    return entry;
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'revision': revision,
    'epoch': epoch,
    'name': name,
    'kind': kind.name,
    'created': created.toUtc().toIso8601String(),
    'modified': modified.toUtc().toIso8601String(),
    'device': device,
    'parent': parent,
    'blob': blob,
    'sha256': sha256,
    'body': body,
    'size': size,
    'deleted': deleted,
    if (chunked) 'chunked': true,
  };

  Entry next(
    String source, {
    String? name,
    String? body,
    String? revisionId,
    bool deleted = false,
  }) => Entry(
    id: id,
    revision: revisionId ?? newId(),
    parent: revision,
    epoch: epoch,
    name: name ?? this.name,
    kind: kind,
    device: source,
    created: created,
    modified: DateTime.now().toUtc(),
    blob: blob,
    sha256: sha256,
    body: deleted ? null : body ?? this.body,
    deleted: deleted,
    chunked: chunked,
    size: body == null ? size : utf8.encode(body).length,
  );
}

String uploadPartName(String epoch, String blob, int part) =>
    '$epoch-$blob-${part.toRadixString(16)}';

class Draft {
  const Draft(this.id, this.name, this.body, this.base);
  final String id, name, body;
  final Entry? base;
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'body': body,
    'base': base?.toJson(),
  };
  factory Draft.fromJson(Map<String, dynamic> data) => Draft(
    data['id'] as String,
    data['name'] as String,
    data['body'] as String,
    data['base'] == null
        ? null
        : Entry.fromJson(data['base'] as Map<String, dynamic>),
  );
}

List<Entry> currentEntries(Iterable<Entry> events, String epoch) {
  final active = events.where((event) => event.epoch == epoch).toList();
  final deleted = {
    for (final event in active)
      if (event.deleted) event.id,
  };
  final superseded = {
    for (final event in active)
      if (event.parent != null) (event.id, event.parent),
  };
  return active
      .where(
        (event) =>
            !deleted.contains(event.id) &&
            !superseded.contains((event.id, event.revision)),
      )
      .toList()
    ..sort((a, b) {
      final timeOrder = b.modified.compareTo(a.modified);
      return timeOrder == 0 ? b.revision.compareTo(a.revision) : timeOrder;
    });
}

class CloudPolicy {
  const CloudPolicy({
    this.fileDays = 0,
    this.historyDays = 0,
    this.cleanup = false,
    this.expireTexts = false,
  });
  final int fileDays, historyDays;
  final bool cleanup, expireTexts;

  factory CloudPolicy.fromJson(Map<String, dynamic> json) => CloudPolicy(
    fileDays: const [0, 1, 3, 7, 30, 90].contains(json['fileDays'])
        ? json['fileDays'] as int
        : 0,
    historyDays: const [0, 30, 90].contains(json['historyDays'])
        ? json['historyDays'] as int
        : 0,
    cleanup: json['cleanup'] == true,
    expireTexts: json['expireTexts'] == true,
  );

  Map<String, dynamic> toJson() => {
    'fileDays': fileDays,
    'historyDays': historyDays,
    'cleanup': cleanup,
    'expireTexts': expireTexts,
  };
}

String bytesLabel(num bytes) {
  if (bytes < 1024) return '${bytes.toInt()} Б';
  const units = ['КБ', 'МБ', 'ГБ', 'ТБ'];
  var value = bytes / 1024;
  var index = 0;
  while (value >= 1024 && index < units.length - 1) {
    value /= 1024;
    index++;
  }
  return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[index]}';
}
