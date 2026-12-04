import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'cloud_space.dart';
import 'local_store.dart';
import 'model.dart';
import 'platform_files.dart';
import 'webdav.dart';

enum CloudStatus { connecting, connected, offline }

enum TransferStatus {
  queued,
  running,
  waitingConnection,
  done,
  failed,
  cancelled,
}

int _retryDelay(int failures) => math.min(60, 3 << math.min(5, failures));

class Transfer extends ChangeNotifier {
  Transfer(
    this.key,
    this.name,
    this.downloading,
    this.work, {
    this.temporaryFile,
    this.discard,
  });
  final String key, name;
  final bool downloading;
  final Future<void> Function(Transfer transfer) work;
  final File? temporaryFile;
  final Future<void> Function()? discard;
  var status = TransferStatus.queued;
  var token = TransferCancel();
  String? error;
  DateTime? retryAt;
  int _connectionFailures = 0;
  int size = 0, moved = 0;
  double speed = 0;
  int _lastTime = 0, _lastBytes = 0;
  final _timer = Stopwatch();
  bool get active =>
      status == TransferStatus.queued || status == TransferStatus.running;

  void progress(int bytes) {
    if (bytes < moved) {
      _lastBytes = bytes;
      speed = 0;
    }
    moved = bytes;
    final now = _timer.elapsedMilliseconds;
    if (now - _lastTime < 100 && moved != size) return;
    if (now > _lastTime) {
      final instant = (moved - _lastBytes) * 1000 / (now - _lastTime);
      speed = speed == 0 ? instant : (speed * .7 + instant * .3);
    }
    _lastTime = now;
    _lastBytes = moved;
    notifyListeners();
  }

  void cancel() {
    if (status == TransferStatus.queued) {
      status = TransferStatus.cancelled;
      notifyListeners();
    }
    token.cancel();
  }

  Future<void> run() async {
    status = TransferStatus.running;
    _timer
      ..reset()
      ..start();
    notifyListeners();
    try {
      await work(this);
      status = TransferStatus.done;
      _connectionFailures = 0;
    } catch (problem) {
      status = token.cancelled
          ? TransferStatus.cancelled
          : TransferStatus.failed;
      if (!token.cancelled &&
          !downloading &&
          problem is BridgeError &&
          problem.retryable) {
        status = TransferStatus.waitingConnection;
        final seconds = _retryDelay(_connectionFailures++);
        retryAt = DateTime.now().add(
          Duration(seconds: problem.status == 429 ? 60 : seconds),
        );
      }
      error = errorLabel(problem);
    } finally {
      _timer.stop();
      notifyListeners();
    }
  }

  void requeue({bool automatic = false}) {
    token = TransferCancel();
    moved = 0;
    _lastBytes = 0;
    _lastTime = 0;
    speed = 0;
    error = null;
    retryAt = null;
    if (!automatic) _connectionFailures = 0;
    status = TransferStatus.queued;
    notifyListeners();
  }
}

String errorLabel(Object error) {
  if (error is BridgeError) return error.message;
  if (error is FileSystemException) {
    if (const [28, 39, 112].contains(error.osError?.errorCode)) {
      return 'На устройстве недостаточно места.';
    }
    return 'Нет доступа к локальному файлу или папке.';
  }
  return 'Не удалось выполнить действие. Повторите попытку.';
}

class Bridge extends ChangeNotifier {
  Bridge(this.store, {WebDav Function(Account)? client})
    : _client = client ?? WebDav.new;

  final LocalStore store;
  final WebDav Function(Account) _client;
  final Map<String, dynamic> personal = {};
  final Map<String, Transfer> transfers = {};
  final _discarding = <String, Future<void>>{};
  final _running = <Transfer>{};
  final _pendingEvents = <String, Entry>{};
  final Map<String, File> sessionDownloads = {};
  Future<bool> Function()? flushEditor;

  Account? account;
  CloudSpace? _space;
  CloudStatus status = CloudStatus.connecting;
  String? syncError;
  CloudPolicy policy = const CloudPolicy();
  List<Entry> entries = [];
  List<Draft> drafts = [];
  Map<String, Entry> _events = {};
  String _epoch = initialEpoch;
  bool _loading = true;
  bool _layoutReady = false;
  bool clearing = false;
  Future<void>? _refreshing;
  bool _refreshingFull = false;
  Future<void>? _mutationTail;
  Timer? _periodic;
  bool _foreground = true;
  int _mutations = 0;
  int _syncFailures = 0;
  DateTime? _lastFullSync;
  DateTime? _lastCleanup;

  bool get loading => _loading;
  bool get busy =>
      clearing ||
      _mutations != 0 ||
      transfers.values.any((item) => item.active);
  int get usedBytes => {
    for (final entry in entries)
      if (entry.blob != null) entry.blob!: entry.size,
  }.values.fold(0, (sum, size) => sum + size);
  String get deviceLabel => Platform.isWindows ? 'Windows' : 'Android';
  static const smartSync = -1;
  bool get returnHomeAfterSend => personal['returnHomeAfterSend'] != false;
  int get syncSeconds => switch (personal['syncSeconds']) {
    final int seconds
        when const [smartSync, 0, 15, 30, 60, 120].contains(seconds) =>
      seconds,
    _ => smartSync,
  };

  Future<void> initialize() async {
    try {
      personal.addAll(await store.personal());
      account = await store.readAccount();
      if (account != null) {
        _space = CloudSpace(_client(account!));
        await _readLocal(account!);
      }
    } catch (error) {
      syncError = errorLabel(error);
    } finally {
      _loading = false;
      notifyListeners();
    }
    if (account != null) _startSync();
  }

  Future<void> _readLocal(Account owner) async {
    final cached = await store.cloud(owner);
    try {
      _epoch = cached['epoch'] as String? ?? initialEpoch;
      policy = CloudPolicy.fromJson(
        (cached['policy'] as Map<String, dynamic>?) ?? {},
      );
      _events = {
        for (final row in (cached['events'] as List? ?? []))
          if (row is Map<String, dynamic>)
            row['revision'] as String: Entry.fromJson(row),
      };
      _publishList();
    } catch (_) {
      _events = {};
      entries = [];
    }
    drafts = await store.drafts(owner);
  }

  Future<void> connect(Account candidate, {bool create = false}) async {
    final space = CloudSpace(_client(candidate));
    try {
      await space.dav.connect(create: create);
      await space.readEpoch();
      await store.saveAccount(candidate);
    } catch (_) {
      space.dav.close();
      rethrow;
    }
    _space = space;
    _layoutReady = true;
    account = candidate;
    syncError = null;
    status = CloudStatus.connecting;
    await _readLocal(candidate);
    notifyListeners();
    _startSync();
  }

  Future<void> disconnect() async {
    if (busy) throw const BridgeError('Дождитесь окончания операций.');
    await store.removeAccount();
    _periodic?.cancel();
    _space?.dav.close();
    _space = null;
    _refreshing = null;
    _layoutReady = false;
    account = null;
    _events = {};
    _pendingEvents.clear();
    entries = [];
    drafts = [];
    _epoch = initialEpoch;
    _lastCleanup = null;
    _lastFullSync = null;
    _syncFailures = 0;
    syncError = null;
    policy = const CloudPolicy();
    transfers.clear();
    sessionDownloads.clear();
    notifyListeners();
  }

  void _startSync() {
    unawaited(refresh());
    _scheduleSync();
  }

  void setSyncForeground(bool foreground) {
    if (_foreground == foreground) return;
    _foreground = foreground;
    if (foreground && (syncSeconds != 0 || _nextRetry != null)) {
      unawaited(refresh());
    }
    _scheduleSync();
  }

  DateTime? get _nextRetry {
    DateTime? earliest;
    for (final item in transfers.values) {
      final retryAt = item.retryAt;
      if (item.status == TransferStatus.waitingConnection &&
          retryAt != null &&
          (earliest == null || retryAt.isBefore(earliest))) {
        earliest = retryAt;
      }
    }
    return earliest;
  }

  void _scheduleSync() {
    _periodic?.cancel();
    final seconds = syncSeconds;
    final waiting = _nextRetry;
    if (_space == null ||
        (seconds == 0 && waiting == null) ||
        (!_foreground && Platform.isAndroid)) {
      return;
    }
    var delay = switch (seconds) {
      smartSync => _foreground ? 3 : 12,
      0 => 120,
      _ => _foreground ? seconds : math.max(seconds, 120),
    };
    if (waiting != null) {
      final untilRetry = waiting.difference(DateTime.now()).inMilliseconds;
      delay = math.min(delay, math.max(1, (untilRetry / 1000).ceil()));
    }
    if (status == CloudStatus.offline) {
      delay = math.max(delay, _retryDelay(math.max(0, _syncFailures - 1)));
    }
    _periodic = Timer(Duration(seconds: delay), () async {
      final timer = _periodic;
      final lastFull = _lastFullSync;
      await _checkCloud(
        full:
            (seconds != smartSync && seconds != 0) ||
            status != CloudStatus.connected ||
            lastFull == null ||
            DateTime.now().difference(lastFull) >= const Duration(seconds: 30),
      );
      if (identical(_periodic, timer)) _scheduleSync();
    });
  }

  Future<void> refresh() async {
    final mutations = _mutationTail;
    if (mutations != null) await mutations;
    await _checkCloud(full: true);
  }

  Future<void> _checkCloud({required bool full}) async {
    final owner = account;
    final space = _space;
    if (space == null || owner == null || clearing || _mutations > 0) return;
    final pending = _refreshing;
    if (pending != null) {
      final needsFull = full && !_refreshingFull;
      await pending;
      if (needsFull && _space == space) await _checkCloud(full: true);
      return;
    }
    final next = _refresh(space, owner, full: full);
    _refreshing = next;
    _refreshingFull = full;
    try {
      await next;
    } finally {
      if (identical(_refreshing, next)) {
        _refreshing = null;
        if (status == CloudStatus.connected &&
            (_foreground || !Platform.isAndroid)) {
          _resumeUploads();
        }
      }
    }
  }

  Future<void> _refresh(
    CloudSpace space,
    Account owner, {
    required bool full,
  }) async {
    try {
      if (!_layoutReady) {
        await space.dav.connect();
        if (_space != space) return;
        _layoutReady = true;
      }
      var epoch = _epoch;
      var nextPolicy = policy;
      final Map<String, Entry> events;
      if (full) {
        epoch = await space.readEpoch();
        final results = await (
          space.readEvents(_events),
          space.readPolicy(),
        ).wait;
        (events, nextPolicy) = results;
      } else {
        events = await space.readEvents(_events);
        if (!mapEquals(_events, events)) epoch = await space.readEpoch();
      }
      if (_space != space) return;
      final changed =
          _epoch != epoch ||
          !mapEquals(_events, events) ||
          !mapEquals(policy.toJson(), nextPolicy.toJson());
      final oldStatus = status;
      final oldError = syncError;
      _epoch = epoch;
      _events = events;
      policy = nextPolicy;
      status = CloudStatus.connected;
      _syncFailures = 0;
      if (full) _lastFullSync = DateTime.now();
      if (full || oldStatus != status) syncError = null;
      if (changed) {
        _publishList();
      }
      if (changed || oldStatus != status || oldError != syncError) {
        notifyListeners();
      }
      if (changed) await _saveCache(owner);
      if (_space != space) return;
      if (!full) return;
      final lastCleanup = _lastCleanup;
      if (policy.cleanup &&
          !busy &&
          (lastCleanup == null ||
              DateTime.now().difference(lastCleanup) >
                  const Duration(hours: 1))) {
        await _expire(space);
      }
      if (!busy) {
        if (!await _finishDeletes(space, owner)) {
          syncError = 'Часть удалённых файлов ещё очищается. Попытка повторится при обновлении.';
        }
      }
      if (_space == space && syncError != null) notifyListeners();
    } catch (error) {
      if (_space != space) return;
      final oldStatus = status;
      final oldError = syncError;
      status = CloudStatus.offline;
      final cause = error is ParallelWaitError
          ? error.errors.$1?.error ?? error.errors.$2?.error ?? error
          : error;
      _syncFailures = cause is BridgeError && cause.status == 429
          ? 6
          : _syncFailures + 1;
      syncError = errorLabel(cause);
      if (status != oldStatus || syncError != oldError) notifyListeners();
    }
  }

  Future<void> _saveCache(Account owner) => store
      .saveCloud(owner, {
        'epoch': _epoch,
        'policy': policy.toJson(),
        'events': _events.values.map((entry) => entry.toJson()).toList(),
      })
      .catchError((Object _) {});

  void _publishList() => entries = currentEntries(
    {
      ..._events,
      for (final entry in _pendingEvents.values) entry.revision: entry,
    }.values,
    _epoch,
  );

  bool isPending(Entry entry) =>
      _pendingEvents[entry.id]?.revision == entry.revision;

  Future<void> setPersonal(String key, Object? value) async {
    personal[key] = value;
    if (key == 'syncSeconds') {
      if (syncSeconds != 0 && _foreground) unawaited(refresh());
      _scheduleSync();
    }
    notifyListeners();
    await store.savePersonal(Map.of(personal));
  }

  Future<T> _mutate<T>(
    Future<T> Function(CloudSpace space, Account owner) action,
  ) => _withSpace((space, owner) async {
    final previous = _mutationTail ?? _refreshing;
    final operation = () async {
      await previous;
      return action(space, owner);
    }();
    final done = operation.then<void>((_) {}, onError: (Object _) {});
    _mutationTail = done;
    _mutations++;
    notifyListeners();
    try {
      return await operation;
    } finally {
      _mutations--;
      if (identical(_mutationTail, done)) _mutationTail = null;
      if (_space == space) notifyListeners();
    }
  });

  Future<T> _withSpace<T>(
    Future<T> Function(CloudSpace space, Account owner) action,
  ) async {
    final owner = account;
    final space = _space;
    if (space == null || owner == null || clearing) {
      throw const BridgeError('Подключитесь к Koofr и повторите попытку.');
    }
    return action(space, owner);
  }

  Future<T> _showPending<T>(Entry entry, Future<T> Function() action) async {
    if (_space == null || clearing) {
      throw const BridgeError('Подключитесь к Koofr и повторите попытку.');
    }
    if (_pendingEvents.containsKey(entry.id)) {
      throw const BridgeError('Дождитесь завершения синхронизации записи.');
    }
    _pendingEvents[entry.id] = entry;
    _publishList();
    notifyListeners();
    try {
      return await action();
    } finally {
      if (identical(_pendingEvents[entry.id], entry)) {
        _pendingEvents.remove(entry.id);
        _publishList();
        if (_space != null) notifyListeners();
      }
      unawaited(refresh());
    }
  }

  Future<void> _commit(
    CloudSpace space,
    Account owner,
    Entry entry, {
    String? pendingId,
  }) async {
    await space.publish(entry);
    if (_space != space) return;
    _acceptEntry(entry, pendingId);
    await _saveCache(owner);
  }

  void _acceptEntry(Entry entry, String? pendingId) {
    _pendingEvents.remove(pendingId);
    _epoch = entry.epoch;
    _events[entry.revision] = entry;
    _publishList();
    notifyListeners();
  }

  Future<void> changePolicy(String key, Object value) =>
      _mutate((space, owner) async {
        policy = await space.changePolicy(key, value);
        _lastCleanup = null;
        await _saveCache(owner);
      }).whenComplete(() => unawaited(refresh()));

  Future<(int?, int?)> quota() async {
    final space = _space;
    if (space == null) return (null, null);
    final properties = await space.dav.properties(
      const [],
      children: false,
      quota: true,
    );
    final value = properties.first.properties;
    return (
      int.tryParse(value['quota-used-bytes'] ?? ''),
      int.tryParse(value['quota-available-bytes'] ?? ''),
    );
  }

  Future<void> saveDraft(Draft draft) async {
    final owner = account;
    if (owner == null) return;
    await store.saveDraft(owner, draft);
    drafts = [draft, ...drafts.where((other) => other.id != draft.id)];
    notifyListeners();
  }

  Future<void> discardDraft(String id) async {
    final owner = account;
    if (owner == null) return;
    await store.removeDraft(owner, id);
    drafts = drafts.where((item) => item.id != id).toList();
    notifyListeners();
  }

  Future<Entry> saveText(Draft draft) async {
    final title = validateName(draft.name);
    final size = utf8.encode(draft.body).length;
    if (size > 4 * 1024 * 1024) {
      throw const BridgeError(
        'Текст превышает 4 МБ. Его можно отправить файлом TXT.',
      );
    }
    final base = draft.base;
    final now = DateTime.now().toUtc();
    bool removed(String epoch, Iterable<Entry> events) =>
        base != null &&
        (base.epoch != epoch ||
            events.any(
              (event) =>
                  event.id == base.id && event.epoch == epoch && event.deleted,
            ));

    Entry buildEvent(String epoch, String revision, bool removed) =>
        base == null || removed
        ? Entry(
            id: draft.id,
            revision: revision,
            epoch: epoch,
            name: title,
            kind: EntryKind.text,
            created: now,
            modified: now,
            device: deviceLabel,
            body: draft.body,
            size: size,
          )
        : base.next(
            deviceLabel,
            name: title,
            body: draft.body,
            revisionId: revision,
          );
    final pending = buildEvent(
      _epoch,
      newId(),
      removed(_epoch, _events.values),
    );
    return _showPending(
      pending,
      () => _mutate((space, owner) async {
        final epoch = await space.readEpoch();
        final live = base == null || base.epoch != epoch
            ? const <Entry>[]
            : (await space.readEvents(_events)).values;
        final revision = sha256
            .convert(
              utf8.encode(
                jsonEncode([
                  draft.id,
                  base?.revision,
                  epoch,
                  title,
                  draft.body,
                ]),
              ),
            )
            .toString()
            .substring(0, 32);
        Entry? existing;
        try {
          existing = Entry.fromJson(
            await space.dav.readJson('events', '$revision.json'),
          );
        } on BridgeError catch (error) {
          if (error.status != 404) rethrow;
        }
        if (existing != null) {
          if (existing.epoch != epoch || existing.revision != revision) {
            throw const BridgeError(
              'Не удалось подтвердить предыдущую версию текста.',
            );
          }
          _acceptEntry(existing, pending.id);
          await _saveCache(owner);
        } else {
          existing = buildEvent(epoch, revision, removed(epoch, live));
          await _commit(space, owner, existing, pendingId: pending.id);
        }
        await discardDraft(draft.id);
        return existing;
      }),
    );
  }

  Future<void> rename(Entry entry, String value) async {
    final name = validateName(value);
    if (name == entry.name) return;
    final next = entry.next(deviceLabel, name: name);
    await _showPending(
      next,
      () => _mutate(
        (space, owner) => _commit(space, owner, next, pendingId: next.id),
      ),
    );
  }

  Future<void> delete(Entry entry) {
    final next = entry.next(deviceLabel, deleted: true);
    return _showPending(
      next,
      () => _mutate((space, owner) => _delete(space, owner, entry, next: next)),
    );
  }

  Future<void> _delete(
    CloudSpace space,
    Account owner,
    Entry entry, {
    Entry? next,
  }) async {
    if (_events.values.any(
      (event) =>
          event.id == entry.id && event.epoch == entry.epoch && event.deleted,
    )) {
      return;
    }
    await _commit(
      space,
      owner,
      next ?? entry.next(deviceLabel, deleted: true),
      pendingId: next?.id,
    );
  }

  Future<bool> _finishDeletes(CloudSpace space, Account owner) async {
    final deleted = {
      for (final event in _events.values)
        if (event.epoch == _epoch && event.deleted) event.id,
    };
    final pending = <String, List<Entry>>{};
    for (final event in _events.values) {
      if (!event.deleted &&
          event.epoch == _epoch &&
          deleted.contains(event.id)) {
        (pending[event.id] ??= []).add(event);
      }
    }
    if (pending.isEmpty) return true;
    var complete = true;
    var changed = false;
    for (final revisions in pending.values) {
      try {
        final payloads = revisions.expand((entry) => entry.payloads).toSet();
        for (final (folder, name) in payloads) {
          await space.dav.remove(folder, name);
          if (_space != space) return false;
        }
        for (final entry in revisions) {
          sessionDownloads.remove(entry.blob);
          await space.dav.remove('events', '${entry.revision}.json');
          if (_space != space) return false;
          _events.remove(entry.revision);
          changed = true;
        }
      } catch (_) {
        complete = false;
      }
    }
    if (_space == space && changed) await _saveCache(owner);
    return complete;
  }

  Future<void> _expire(CloudSpace space) async {
    final owner = account;
    if (owner == null) return;
    _lastCleanup = DateTime.now();
    _mutations++;
    try {
      for (final entry in List<Entry>.of(entries)) {
        final isFile = entry.kind == EntryKind.file;
        final days = isFile
            ? policy.fileDays
            : (policy.expireTexts ? policy.historyDays : 0);
        if (days > 0 &&
            DateTime.now().difference(entry.modified).inDays >= days) {
          await _delete(space, owner, entry);
        }
      }
    } finally {
      _mutations--;
      notifyListeners();
    }
  }

  Future<List<String>> clear() async {
    final space = _space;
    if (space == null || busy) {
      throw const BridgeError('Сначала завершите текущие операции.');
    }
    clearing = true;
    notifyListeners();
    try {
      await _refreshing;
      return await space.clear();
    } finally {
      clearing = false;
      await refresh();
      notifyListeners();
    }
  }

  void upload(File source, String originalName, {bool temporary = false}) {
    if (account == null || clearing) {
      throw const BridgeError('Сначала подключитесь к Koofr.');
    }
    final name = validateName(originalName);
    final key = 'up:${source.absolute.path}';
    final previous = transfers[key];
    if (previous != null && previous.status != TransferStatus.done) {
      retry(previous);
      return;
    }
    var id = newId();
    var revision = newId();
    Entry? staged;
    ChunkedUpload? chunks;
    Future<bool> published(CloudSpace space) async {
      if (_events.containsKey(revision)) return true;
      try {
        final event = await space.dav.readJson('events', '$revision.json');
        return event['id'] == id;
      } on BridgeError catch (error) {
        if (error.status == 404) return false;
        rethrow;
      }
    }

    Future<void> forget(Account owner) =>
        store.removePendingUpload(owner, source).catchError((Object _) {});

    Future<void> discard(CloudSpace space, Account owner) async {
      final upload = chunks;
      if (upload == null && staged == null) return;
      await forget(owner);
      try {
        if (!await published(space)) {
          if (upload != null) {
            await upload.discard(space.dav);
          } else {
            await space.dav.bestEffortDelete('blobs', id);
          }
        }
      } catch (_) {
        // Leave the cloud data intact if its publication could not be checked.
      }
      chunks = null;
      staged = null;
      id = newId();
      revision = newId();
    }

    transfers[key] = Transfer(
      key,
      name,
      false,
      (transfer) => _withSpace((space, owner) async {
        final epoch = await _mutate((space, _) => space.readEpoch());
        transfer.token.check();
        if (staged != null && staged!.epoch != epoch ||
            chunks != null && chunks!.epoch != epoch) {
          await discard(space, owner);
        }
        var event = staged;
        if (event == null) {
          final info = await source.stat();
          if (info.type != FileSystemEntityType.file) {
            throw const BridgeError('Исходный файл недоступен.');
          }
          transfer.size = info.size;
          if (chunks != null && !chunks!.matches(info)) {
            await discard(space, owner);
          }
          final chunked = info.size > uploadPartSize;
          final String hash;
          if (chunked) {
            if (chunks == null) {
              final saved = ChunkedUpload.restore(
                await store.pendingUpload(owner, source),
                epoch,
                info,
              );
              if (saved != null &&
                  !_events.values.any(
                    (entry) => entry.id == saved.blob && entry.deleted,
                  )) {
                id = saved.blob;
                revision = saved.revision;
                if (await published(space)) {
                  await forget(owner);
                  return;
                }
                chunks = saved;
              }
            }
            final upload = chunks ??= ChunkedUpload(epoch, id, revision, info);
            Future<void> checkpoint() => store
                .savePendingUpload(owner, source, upload.toJson())
                .catchError((Object _) {});
            await checkpoint();
            hash = await space.dav.uploadChunks(
              source,
              upload,
              transfer.token,
              transfer.progress,
              checkpoint,
            );
          } else {
            hash = await space.dav.upload(
              source,
              id,
              info.size,
              transfer.token,
              transfer.progress,
            );
          }
          final now = DateTime.now().toUtc();
          event = Entry(
            id: id,
            revision: revision,
            epoch: epoch,
            name: name,
            kind: EntryKind.file,
            created: now,
            modified: now,
            device: deviceLabel,
            blob: id,
            size: transfer.size,
            sha256: hash,
            chunked: chunked,
          );
          staged = event;
        }
        try {
          final ready = event;
          await _mutate((space, owner) {
            transfer.token.check();
            return _commit(space, owner, ready);
          });
          if (event.chunked) await forget(owner);
        } catch (_) {
          if (transfer.token.cancelled && !event.chunked) {
            await discard(space, owner);
          }
          rethrow;
        }
      }),
      temporaryFile: temporary ? source : null,
      discard: () async {
        final space = _space;
        final owner = account;
        if (space != null && owner != null) await discard(space, owner);
      },
    );
    _startQueue();
  }

  Future<File?> cachedFile(Entry entry, {bool verifyContents = true}) async {
    final owner = account;
    final blob = entry.blob;
    if (owner == null || blob == null) return null;
    final previous = sessionDownloads[blob];
    if (!verifyContents && previous != null) {
      try {
        final size = await previous.length();
        if (account != owner) return null;
        if (size == entry.size && identical(previous, sessionDownloads[blob])) {
          return previous;
        }
      } on FileSystemException {
        // The file may have moved since this session first found it.
      }
    }
    final file = await store.knownDownload(
      owner,
      entry,
      verifyContents: verifyContents,
    );
    if (account != owner) return null;
    final current = sessionDownloads[blob];
    if (current != null && current.path != previous?.path) {
      // A download may have supplied a newer file while the record was read.
      return verifyContents ? cachedFile(entry) : current;
    }
    if (file != null) {
      sessionDownloads[blob] = file;
    } else {
      sessionDownloads.remove(blob);
    }
    return file;
  }

  Future<File> ensureDownloaded(
    Entry entry, {
    bool verifyContents = true,
  }) async {
    final owner = account;
    final local = await cachedFile(entry, verifyContents: verifyContents);
    if (local != null) return local;
    if (account != owner) {
      throw const BridgeError('Аккаунт изменился. Повторите действие.');
    }
    final transfer = download(entry);
    final complete = Completer<void>();
    void settle() {
      if (!transfer.active && !complete.isCompleted) complete.complete();
    }

    transfer.addListener(settle);
    try {
      settle();
      await complete.future;
    } finally {
      transfer.removeListener(settle);
    }
    if (transfer.status != TransferStatus.done) {
      throw BridgeError(transfer.error ?? 'Скачивание отменено.');
    }
    final file = account == owner ? sessionDownloads[entry.blob] : null;
    if (file == null) {
      throw const BridgeError('Локальная копия файла недоступна.');
    }
    return file;
  }

  Future<bool> hasDownloadRecord(Entry entry) async {
    final owner = account;
    return owner != null && await store.hasDownloadRecord(owner, entry);
  }

  Future<Directory> downloadFolderForName(String name) {
    final category = PlatformFiles.isPhoto(name)
        ? 'photoFolder'
        : p.extension(name).toLowerCase() == '.txt'
        ? 'textFolder'
        : 'fileFolder';
    return store.downloads(
      (personal[category] ?? personal['downloadFolder']) as String?,
    );
  }

  Transfer download(Entry entry) {
    if (account == null || clearing) {
      throw const BridgeError('Облако сейчас недоступно.');
    }
    final key = 'down:${entry.blob}';
    final existing = transfers[key];
    if (existing != null && existing.active) return existing;
    if (existing != null && existing.status != TransferStatus.done) {
      retry(existing);
      return existing;
    }
    File? partial;
    final transfer = Transfer(
      key,
      entry.name,
      true,
      (job) => _withSpace((space, owner) async {
        final folder = await downloadFolderForName(entry.name);
        final temp = partial = store.partialDownload(owner, entry, folder);
        await temp.parent.create(recursive: true);
        job.size = entry.size;
        await space.dav.download(
          entry,
          temp,
          job.token,
          job.progress,
          resume: true,
        );
        job.token.check();
        final destination = Platform.isWindows
            ? folder
            : Directory(p.join(folder.path, entry.blob!, newId()));
        final file = await PlatformFiles.saveFile(
          temp,
          destination,
          name: entry.name,
          move: true,
        );
        await store.recordDownload(owner, entry, file);
        sessionDownloads[entry.blob!] = file;
      }),
      discard: () async {
        final file = partial;
        if (file == null) return;
        try {
          await file.delete();
        } on FileSystemException {
          // The partial file may already have been moved or removed.
        }
      },
    );
    transfers[key] = transfer;
    _startQueue();
    return transfer;
  }

  void retry(Transfer item) {
    if (item.active || clearing || !identical(transfers[item.key], item)) {
      return;
    }
    item.requeue();
    _startQueue();
  }

  void dismiss(Transfer item) {
    if (item.active || !identical(transfers[item.key], item)) return;
    transfers.remove(item.key);
    unawaited(_deleteIncoming(item.temporaryFile));
    final discard = item.discard;
    if (discard != null) {
      final previous = _discarding[item.key];
      late final Future<void> pending;
      pending =
          Future<void>(() async {
            await previous;
            await discard();
          }).whenComplete(() {
            if (identical(_discarding[item.key], pending)) {
              _discarding.remove(item.key);
            }
          });
      _discarding[item.key] = pending;
    }
    notifyListeners();
  }

  void _startQueue() {
    notifyListeners();
    var downloads = _running.where((item) => item.downloading).length;
    var uploads = _running.length - downloads;
    for (final item in List.of(transfers.values)) {
      if (item.status != TransferStatus.queued || _running.contains(item)) {
        continue;
      }
      if (item.downloading ? downloads >= 2 : uploads >= 2) continue;
      if (item.downloading) {
        downloads++;
      } else {
        uploads++;
      }
      _running.add(item);
      unawaited(_runTransfer(item));
    }
  }

  void _resumeUploads() {
    if (clearing) return;
    final now = DateTime.now();
    final ready = transfers.values
        .where(
          (item) =>
              item.status == TransferStatus.waitingConnection &&
              !item.retryAt!.isAfter(now),
        )
        .toList();
    if (ready.isEmpty) return;
    for (final item in ready) {
      item.requeue(automatic: true);
    }
    _startQueue();
  }

  Future<void> _runTransfer(Transfer item) async {
    final space = _space;
    try {
      final pending = _discarding[item.key];
      if (pending != null) await pending;
      if (_space != space ||
          item.status != TransferStatus.queued ||
          !identical(transfers[item.key], item)) {
        return;
      }
      await item.run();
      if (item.status == TransferStatus.done) {
        unawaited(_deleteIncoming(item.temporaryFile));
      }
    } finally {
      _running.remove(item);
      if (_space == space && space != null) {
        if (item.status == TransferStatus.waitingConnection) _scheduleSync();
        _startQueue();
      }
    }
  }

  Future<void> _deleteIncoming(File? file) async {
    if (file == null) return;
    try {
      await file.delete();
      await file.parent.delete();
    } on FileSystemException {
      // The system can reclaim this cache independently.
    }
  }

  @override
  void dispose() {
    _periodic?.cancel();
    for (final item in transfers.values.where((item) => item.active)) {
      item.cancel();
    }
    _space?.dav.close();
    _space = null;
    super.dispose();
  }
}
