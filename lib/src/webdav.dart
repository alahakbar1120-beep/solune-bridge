import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:xml/xml.dart';

import 'model.dart';

const _idleTimeout = Duration(seconds: 25);
const _parallelParts = 3;

class TransferCancel {
  bool _cancelled = false;
  final _requests = <HttpClientRequest>{};
  bool get cancelled => _cancelled;

  void cancel() {
    _cancelled = true;
    for (final request in _requests) {
      request.abort(const BridgeError('Передача отменена.'));
    }
  }

  void check() {
    if (_cancelled) throw const BridgeError('Передача отменена.');
  }
}

class _HashResult implements Sink<Digest> {
  late Digest digest;
  @override
  void add(Digest data) => digest = data;
  @override
  void close() {}
}

class ChunkedUpload {
  ChunkedUpload(this.epoch, this.blob, this.revision, this.source);

  final String epoch, blob, revision;
  final FileStat source;
  int _attemptedParts = 0;
  final _completedParts = <int, String>{};

  bool matches(FileStat current) =>
      current.type == FileSystemEntityType.file &&
      current.size == source.size &&
      current.modified == source.modified;

  static ChunkedUpload? restore(
    Map<String, dynamic> data,
    String epoch,
    FileStat source,
  ) {
    final blob = data['blob'];
    final revision = data['revision'];
    final parts = data['parts'];
    final count = (source.size + uploadPartSize - 1) ~/ uploadPartSize;
    if (data['epoch'] != epoch ||
        data['size'] != source.size ||
        data['modified'] != source.modified.microsecondsSinceEpoch ||
        blob is! String ||
        !idPattern.hasMatch(blob) ||
        revision is! String ||
        !idPattern.hasMatch(revision) ||
        parts is! List ||
        parts.length > count ||
        !parts.every(
          (part) =>
              part == null || (part is String && digestPattern.hasMatch(part)),
        )) {
      return null;
    }
    final attempted = data['attempted'];
    return ChunkedUpload(epoch, blob, revision, source)
      .._attemptedParts = attempted is int
          ? attempted.clamp(parts.length, count)
          : math.min(parts.length + 1, count)
      .._completedParts.addEntries([
        for (final (index, part) in parts.indexed)
          if (part is String) MapEntry(index, part),
      ]);
  }

  Map<String, dynamic> toJson() => {
    'epoch': epoch,
    'blob': blob,
    'revision': revision,
    'size': source.size,
    'modified': source.modified.microsecondsSinceEpoch,
    'attempted': _attemptedParts,
    'parts': List.generate(_attemptedParts, (index) => _completedParts[index]),
  };

  Future<void> discard(WebDav dav) async {
    for (var part = 0; part < _attemptedParts; part++) {
      await dav.bestEffortDelete('chunks', uploadPartName(epoch, blob, part));
    }
  }
}

class DavResource {
  const DavResource(this.name, this.properties);
  final String name;
  final Map<String, String> properties;
}

class WebDav {
  WebDav(Account account)
    : _auth =
          'Basic ${base64Encode(utf8.encode('${account.email}:${account.password}'))}',
      endpoint = Uri.https('app.koofr.net', '/dav/Koofr/Solune Bridge/'),
      _uploadParallelism = Platform.isWindows ? 1 : _parallelParts;

  WebDav.forTest(
    this.endpoint,
    Account account, {
    bool sequentialUploads = false,
  }) : _auth =
           'Basic ${base64Encode(utf8.encode('${account.email}:${account.password}'))}',
       _uploadParallelism = sequentialUploads ? 1 : _parallelParts;

  final Uri endpoint;
  final String _auth;
  final int _uploadParallelism;
  final _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 12)
    ..autoUncompress = false;

  static const folders = [
    'events',
    'blobs',
    'staging',
    'policy',
    'epochs',
    'chunks',
  ];

  Uri _url(List<String> path, {bool folder = false}) {
    final segments = endpoint.pathSegments.where((part) => part.isNotEmpty);
    for (final part in path) {
      if (!RegExp(r'^[a-z0-9][a-z0-9_.-]{0,95}$').hasMatch(part)) {
        throw const BridgeError('Недопустимый облачный путь.');
      }
    }
    if (path.isNotEmpty && !folders.contains(path.first)) {
      throw const BridgeError('Недопустимый облачный путь.');
    }
    return endpoint.replace(
      pathSegments: [
        ...segments,
        if (path.isNotEmpty) 'sb-${path.first}-v1',
        ...path.skip(1),
        if (folder || path.isEmpty) '',
      ],
    );
  }

  Future<void> connect({bool create = false}) async {
    try {
      await properties(const [], children: false);
    } on BridgeError catch (error) {
      if (!create || error.status != 404) rethrow;
      await _makeCollection(const []);
    }
    for (final folder in folders) {
      try {
        await properties([folder], children: false);
      } on BridgeError catch (error) {
        if (error.status != 404) rethrow;
        await _makeCollection([folder]);
      }
    }
  }

  Future<void> _makeCollection(List<String> path) async {
    await _exchange('MKCOL', _url(path, folder: true), const {
      201,
      405,
    }, (response) => response.drain<void>());
    await properties(path, children: false);
  }

  Future<T> _exchange<T>(
    String method,
    Uri uri,
    Set<int> accepted,
    Future<T> Function(HttpClientResponse) consume, {
    Map<String, String> headers = const {},
    List<int>? bytes,
    Stream<List<int>>? stream,
    int? length,
    TransferCancel? cancel,
  }) async {
    HttpClientRequest? request;
    Timer? watchdog;
    try {
      cancel?.check();
      request = await _client.openUrl(method, uri).timeout(_idleTimeout);
      cancel?._requests.add(request);
      cancel?.check();
      request.followRedirects = false;
      request.headers.set(HttpHeaders.authorizationHeader, _auth);
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      headers.forEach(request.headers.set);
      if (length != null || bytes != null) {
        request.contentLength = length ?? bytes!.length;
      }
      if (bytes != null) request.add(bytes);
      if (stream != null) {
        void markProgress() {
          watchdog?.cancel();
          watchdog = Timer(_idleTimeout, () {
            request?.abort(TimeoutException('WebDAV upload stalled'));
          });
        }

        markProgress();
        await request.addStream(
          stream.map((chunk) {
            markProgress();
            return chunk;
          }),
        );
        watchdog?.cancel();
      }
      final response = await request.close().timeout(_idleTimeout);
      if (!accepted.contains(response.statusCode)) {
        await response.drain<void>().timeout(_idleTimeout);
        throw BridgeError(
          _message(response.statusCode),
          status: response.statusCode,
        );
      }
      return await consume(response);
    } on TimeoutException {
      throw const BridgeError(
        'Koofr не ответил вовремя. Повторите попытку.',
        connection: true,
      );
    } on SocketException {
      cancel?.check();
      throw const BridgeError('Нет соединения с Koofr.', connection: true);
    } on HandshakeException {
      throw const BridgeError(
        'Не удалось установить защищённое соединение с Koofr.',
      );
    } on HttpException {
      cancel?.check();
      throw const BridgeError(
        'Соединение прервано. Повторите попытку.',
        connection: true,
      );
    } catch (_) {
      cancel?.check();
      rethrow;
    } finally {
      watchdog?.cancel();
      request?.abort();
      cancel?._requests.remove(request);
    }
  }

  String _message(int status) => switch (status) {
    401 => 'Проверьте почту Koofr и пароль приложения.',
    403 => 'Koofr запретил доступ к этой папке.',
    404 => 'Папка или запись не найдена в Koofr.',
    409 ||
    412 ||
    423 => 'Запись изменилась на другом устройстве. Обновите список.',
    507 => 'В Koofr недостаточно свободного места.',
    429 => 'Koofr ограничил число запросов. Повторите позже.',
    _ => 'Koofr вернул ошибку HTTP $status.',
  };

  Future<List<DavResource>> properties(
    List<String> path, {
    bool children = true,
    bool quota = false,
  }) async {
    final target = _url(path, folder: true);
    final base = target.pathSegments.where((part) => part.isNotEmpty).toList();
    final source = await _exchange(
      'PROPFIND',
      target,
      const {207},
      _readBytes,
      headers: {
        'Depth': children ? '1' : '0',
        'Content-Type': 'application/xml',
      },
      bytes: utf8.encode(
        '<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/>'
        '${quota ? '<d:quota-used-bytes/><d:quota-available-bytes/>' : ''}'
        '</d:prop></d:propfind>',
      ),
    );
    final result = <DavResource>[];
    var found = false;
    try {
      final document = XmlDocument.parse(utf8.decode(source));
      for (final node in document.findAllElements(
        'response',
        namespace: 'DAV:',
      )) {
        final href = node.getElement('href', namespace: 'DAV:')?.innerText;
        if (href == null) continue;
        final url = target.resolve(href);
        if (url.origin != target.origin || url.hasQuery || url.hasFragment) {
          continue;
        }
        final segments = url.pathSegments.toList();
        if (segments.isNotEmpty && segments.last.isEmpty) segments.removeLast();
        if (segments.length < base.length ||
            !base.asMap().entries.every(
              (part) => segments[part.key] == part.value,
            )) {
          continue;
        }
        final values = <String, String>{};
        var isCollection = false;
        for (final stat in node.findElements('propstat', namespace: 'DAV:')) {
          final status = stat
              .getElement('status', namespace: 'DAV:')
              ?.innerText;
          if (status?.split(' ').elementAtOrNull(1) != '200') continue;
          final props = stat.getElement('prop', namespace: 'DAV:');
          if (props == null) continue;
          for (final value in props.childElements) {
            if (value.name.namespaceUri != 'DAV:') continue;
            values[value.name.local] = value.innerText;
            if (value.name.local == 'resourcetype') {
              isCollection =
                  value.getElement('collection', namespace: 'DAV:') != null;
            }
          }
        }
        if (segments.length == base.length && isCollection) {
          found = true;
          if (!children) result.add(DavResource(base.last, values));
        } else if (children &&
            segments.length == base.length + 1 &&
            !isCollection &&
            values.containsKey('resourcetype') &&
            RegExp(r'^[a-z0-9][a-z0-9_.-]{0,95}$').hasMatch(segments.last)) {
          result.add(DavResource(segments.last, values));
        }
      }
    } on FormatException {
      throw const BridgeError('Koofr вернул некорректный список записей.');
    } on XmlException {
      throw const BridgeError('Koofr вернул некорректный список записей.');
    }
    if (!found) {
      throw const BridgeError('Не удалось подтвердить облачную папку.');
    }
    return result;
  }

  Future<List<int>> _readBytes(HttpClientResponse response) async {
    const maximum = 32 * 1024 * 1024;
    final buffer = BytesBuilder(copy: false);
    await for (final bytes in response.timeout(_idleTimeout)) {
      if (buffer.length + bytes.length > maximum) {
        throw const BridgeError(
          'Служебная запись превышает допустимый размер.',
        );
      }
      buffer.add(bytes);
    }
    return buffer.takeBytes();
  }

  Future<Map<String, dynamic>> readJson(String folder, String name) async {
    final data = await _exchange('GET', _url([folder, name]), const {
      200,
    }, _readBytes);
    return jsonDecode(utf8.decode(data)) as Map<String, dynamic>;
  }

  Future<void> publishJson(
    String folder,
    String name,
    Map<String, dynamic> value,
  ) async {
    final stage = '${newId()}.part';
    final encoded = jsonEncode(value);
    var moved = false;
    try {
      await _exchange(
        'PUT',
        _url(['staging', stage]),
        const {200, 201, 204},
        (response) => response.drain<void>().timeout(_idleTimeout),
        bytes: utf8.encode(encoded),
      );
      try {
        await _move(stage, folder, name);
        moved = true;
      } on BridgeError {
        try {
          final published = await readJson(folder, name);
          if (jsonEncode(published) == encoded) return;
        } catch (_) {
          // The original publication error describes this attempt.
        }
        rethrow;
      }
    } finally {
      if (!moved) await bestEffortDelete('staging', stage);
    }
  }

  Future<void> _move(String stage, String folder, String name) => _exchange(
    'MOVE',
    _url(['staging', stage]),
    const {201, 204},
    (response) => response.drain<void>().timeout(_idleTimeout),
    headers: {
      'Destination': _url([folder, name]).toString(),
      'Overwrite': 'F',
    },
  );

  Future<String> upload(
    File input,
    String id,
    int size,
    TransferCancel cancel,
    void Function(int) progress,
  ) async {
    final stage = '${newId()}.part';
    final result = _HashResult();
    final hash = sha256.startChunkedConversion(result);
    var sent = 0;
    var moved = false;
    try {
      await _exchange(
        'PUT',
        _url(['staging', stage]),
        const {200, 201, 204},
        (response) => response.drain<void>().timeout(_idleTimeout),
        length: size,
        cancel: cancel,
        stream: input.openRead().map((chunk) {
          cancel.check();
          hash.add(chunk);
          sent += chunk.length;
          progress(sent);
          return chunk;
        }),
      );
      hash.close();
      cancel.check();
      final stored = await _exchange(
        'HEAD',
        _url(['staging', stage]),
        const {200},
        (response) async {
          final length = response.contentLength;
          await response.drain<void>().timeout(_idleTimeout);
          return length;
        },
        cancel: cancel,
      );
      if (sent != size || stored != size) {
        throw const BridgeError(
          'Размер загруженного файла отличается от оригинала.',
        );
      }
      cancel.check();
      try {
        await _move(stage, 'blobs', id);
        moved = true;
      } on BridgeError catch (error) {
        if (error.status != 412 && !error.retryable) rethrow;
        // The MOVE response may have been lost after the blob was stored.
        // Only reuse the destination when it contains exactly these bytes.
        if (!await _matchesBlob(id, result.digest, cancel)) rethrow;
      }
      return result.digest.toString();
    } finally {
      if (!moved) await bestEffortDelete('staging', stage);
    }
  }

  Future<bool> _matchesBlob(
    String id,
    Digest digest,
    TransferCancel cancel,
  ) async {
    try {
      return digest ==
          await _exchange(
            'GET',
            _url(['blobs', id]),
            const {200},
            (response) => sha256
                .bind(
                  response.timeout(_idleTimeout).map((bytes) {
                    cancel.check();
                    return bytes;
                  }),
                )
                .first,
            cancel: cancel,
          );
    } on BridgeError {
      cancel.check();
      return false;
    }
  }

  Future<String> uploadChunks(
    File input,
    ChunkedUpload state,
    TransferCancel cancel,
    void Function(int) progress,
    Future<void> Function() checkpoint,
  ) async {
    final fullResult = _HashResult();
    final fullHash = sha256.startChunkedConversion(fullResult);
    final size = state.source.size;
    final count = (size + uploadPartSize - 1) ~/ uploadPartSize;
    final file = await input.open();
    var sent = 0;

    Future<void> sendPart(int part, Uint8List bytes, String digest) async {
      await _exchange(
        'PUT',
        _url(['chunks', uploadPartName(state.epoch, state.blob, part)]),
        const {200, 201, 204},
        (response) => response.drain<void>().timeout(_idleTimeout),
        length: bytes.length,
        cancel: cancel,
        stream: (() async* {
          const blockSize = 64 * 1024;
          for (var offset = 0; offset < bytes.length; offset += blockSize) {
            cancel.check();
            final end = math.min(offset + blockSize, bytes.length);
            sent += end - offset;
            progress(sent);
            yield Uint8List.sublistView(bytes, offset, end);
          }
        })(),
      );
      state._completedParts[part] = digest;
    }

    try {
      for (var first = 0; first < count; first += _uploadParallelism) {
        cancel.check();
        final end = math.min(first + _uploadParallelism, count);
        if (end > state._attemptedParts) {
          state._attemptedParts = end;
          await checkpoint();
        }
        final pending = <(int, Uint8List, String)>[];
        for (var part = first; part < end; part++) {
          cancel.check();
          final length = math.min(uploadPartSize, size - part * uploadPartSize);
          final bytes = await file.read(length);
          final digest = sha256.convert(bytes).toString();
          final confirmed = state._completedParts[part];
          if (bytes.length != length ||
              (confirmed != null && confirmed != digest)) {
            throw const BridgeError(
              'Исходный файл изменился. Добавьте его в очередь заново.',
            );
          }
          fullHash.add(bytes);
          if (confirmed == null) {
            pending.add((part, bytes, digest));
          } else {
            sent += length;
            progress(sent);
          }
        }
        if (pending.isNotEmpty) {
          try {
            await Future.wait(
              pending.map((part) => sendPart(part.$1, part.$2, part.$3)),
            );
          } finally {
            await checkpoint();
          }
        }
      }
      cancel.check();
      if (!state.matches(await input.stat())) {
        throw const BridgeError(
          'Исходный файл изменился во время передачи. Повторите отправку.',
        );
      }
      fullHash.close();
      return fullResult.digest.toString();
    } finally {
      await file.close();
    }
  }

  Future<void> _downloadPart(
    (String, String) payload,
    int size,
    int offset,
    TransferCancel cancel,
    Future<void> Function(List<int>) write,
    Future<void> Function() reset,
  ) => _exchange(
    'GET',
    _url([payload.$1, payload.$2]),
    const {200, 206},
    (response) async {
      var received = offset;
      if (response.statusCode == 206) {
        final range = response.headers.value(HttpHeaders.contentRangeHeader);
        if (offset == 0 || range != 'bytes $offset-${size - 1}/$size') {
          await reset();
          throw const BridgeError(
            'Koofr вернул неверную часть файла. Повторите скачивание.',
          );
        }
      } else if (offset > 0) {
        await reset();
        received = 0;
      }
      await for (final chunk in response.timeout(_idleTimeout)) {
        cancel.check();
        received += chunk.length;
        if (received > size) {
          await reset();
          throw const BridgeError('Размер файла в облаке изменился.');
        }
        await write(chunk);
      }
      if (received != size) {
        throw const BridgeError('Скачивание прервалось. Повторите попытку.');
      }
    },
    headers: {if (offset > 0) HttpHeaders.rangeHeader: 'bytes=$offset-'},
    cancel: cancel,
  );

  Future<void> download(
    Entry entry,
    File output,
    TransferCancel cancel,
    void Function(int) progress, {
    bool resume = false,
  }) async {
    final length = resume && await output.exists() ? await output.length() : 0;
    var received = length <= entry.size ? length : 0;
    final result = _HashResult();
    final hash = received == 0 ? sha256.startChunkedConversion(result) : null;
    final out = await output.open(
      mode: received == 0 ? FileMode.write : FileMode.append,
    );
    try {
      if (received > 0) progress(received);
      final payloads = entry.payloads.toList();
      final firstPart = entry.chunked ? received ~/ uploadPartSize : 0;
      for (
        var first = firstPart;
        first < payloads.length && (received < entry.size || entry.size == 0);
        first += _parallelParts
      ) {
        cancel.check();
        final start = first * uploadPartSize;
        final end = math.min(first + _parallelParts, payloads.length);
        int partSize(int part) => entry.chunked
            ? math.min(uploadPartSize, entry.size - part * uploadPartSize)
            : entry.size;
        final buffered = List.generate(
          end - first - 1,
          (_) => BytesBuilder(copy: false),
        );
        var bufferedBytes = 0;
        Future<void> write(List<int> bytes) async {
          await out.writeFrom(bytes);
          hash?.add(bytes);
          received += bytes.length;
        }

        // Stream the leading part to disk so interrupted downloads retain
        // a contiguous prefix. Keep only the following parts in memory.
        await Future.wait([
          _downloadPart(
            payloads[first],
            partSize(first),
            received - start,
            cancel,
            (bytes) async {
              await write(bytes);
              progress(received + bufferedBytes);
            },
            () async {
              await out.truncate(start);
              await out.setPosition(start);
              received = start;
              progress(received);
            },
          ),
          for (var part = first + 1; part < end; part++)
            _downloadPart(payloads[part], partSize(part), 0, cancel, (
              bytes,
            ) async {
              buffered[part - first - 1].add(bytes);
              bufferedBytes += bytes.length;
              if (received > start) progress(received + bufferedBytes);
            }, () async {}),
        ]);
        for (final buffer in buffered) {
          cancel.check();
          await write(buffer.takeBytes());
        }
      }
      await out.flush();
      if (hash == null) {
        result.digest = await sha256
            .bind(
              output.openRead().map((chunk) {
                cancel.check();
                return chunk;
              }),
            )
            .first;
      } else {
        hash.close();
      }
      cancel.check();
      if (received != entry.size || result.digest.toString() != entry.sha256) {
        await out.truncate(0);
        throw const BridgeError(
          'Проверка целостности не пройдена. Повторите скачивание.',
        );
      }
    } finally {
      await out.close();
    }
  }

  Future<void> remove(String folder, String name) async {
    await _exchange('DELETE', _url([folder, name]), const {
      200,
      204,
      404,
    }, (response) => response.drain<void>().timeout(_idleTimeout));
  }

  Future<void> bestEffortDelete(String folder, String name) async {
    try {
      await remove(folder, name);
    } catch (_) {
      // A staged object is never shown as a completed transfer.
    }
  }

  void close() => _client.close(force: true);
}
