import 'dart:async';

import 'model.dart';
import 'webdav.dart';

const initialEpoch = '00000000000000000000000000000000';
final _eventName = RegExp(r'^([a-f0-9]{32})\.json$');
final _orderedName = RegExp(r'^([0-9]{16})-([a-f0-9]{32})\.json$');
final _stageName = RegExp(r'^[a-f0-9]{32}\.part$');
final _chunkName = RegExp(r'^([a-f0-9]{32})-[a-f0-9]{32}-[a-f0-9]{1,12}$');

class CloudSpace {
  CloudSpace(this.dav);
  final WebDav dav;
  String epoch = initialEpoch;
  String? _epochMarker;
  int _epochClock = 0;
  int _policyClock = 0;
  final Map<String, Map<String, dynamic>> _policyEvents = {};

  Future<String> readEpoch() async {
    final markers = (await dav.properties([
      'epochs',
    ])).map((item) => item.name).where(_orderedName.hasMatch).toList()..sort();
    if (markers.isEmpty) {
      epoch = initialEpoch;
      _epochClock = 0;
      _epochMarker = null;
    } else {
      final name = markers.last;
      if (name == _epochMarker) return epoch;
      final match = _orderedName.firstMatch(name)!;
      final value = await dav.readJson('epochs', name);
      if (value['epoch'] != match[2]) {
        throw const BridgeError('Не удалось проверить состояние облака.');
      }
      _epochClock = int.parse(match[1]!);
      epoch = match[2]!;
      _epochMarker = name;
    }
    return epoch;
  }

  Future<Map<String, Entry>> readEvents(Map<String, Entry> cache) async {
    final next = <String, Entry>{};
    final missing = <(String, String)>[];
    for (final item in await dav.properties(['events'])) {
      final revision = _eventName.firstMatch(item.name)?[1];
      if (revision == null) continue;
      final saved = cache[revision];
      if (saved == null) {
        missing.add((item.name, revision));
      } else {
        next[revision] = saved;
      }
    }
    await _batch(missing, (item) async {
      final (name, revision) = item;
      final entry = Entry.fromJson(await dav.readJson('events', name));
      if (entry.revision != revision) {
        throw const BridgeError('Не удалось проверить облачную запись.');
      }
      next[revision] = entry;
    }, ignoreMissing: true);
    return next;
  }

  Future<void> publish(Entry event) async {
    if (event.epoch != await readEpoch()) throw _cleared;
    final name = '${event.revision}.json';
    await dav.publishJson('events', name, event.toJson());
    if (event.epoch != await readEpoch()) {
      await dav.bestEffortDelete('events', name);
      throw _cleared;
    }
  }

  static const _cleared = BridgeError(
    'На другом устройстве выполнена очистка. Обновите список и повторите.',
  );

  Future<CloudPolicy> readPolicy() async {
    final names = (await dav.properties([
      'policy',
    ])).map((item) => item.name).where(_orderedName.hasMatch).toList()..sort();
    await _batch(names, (name) async {
      _policyEvents[name] ??= await dav.readJson('policy', name);
    }, ignoreMissing: true);
    final merged = <String, dynamic>{};
    for (final name in names) {
      final properties = _policyEvents[name];
      if (properties != null) merged.addAll(properties);
    }
    _policyClock = names.isEmpty ? 0 : int.parse(names.last.split('-').first);
    return CloudPolicy.fromJson(merged);
  }

  Future<CloudPolicy> changePolicy(String field, Object value) async {
    await readPolicy();
    final name = _ordered(_policyClock, newId());
    await dav.publishJson('policy', name, {field: value});
    return readPolicy();
  }

  Future<List<String>> clear() async {
    await readEpoch();
    final before = await readEvents(const {});
    final stages = await dav.properties(['staging']);
    final nextEpoch = newId();
    await dav.publishJson('epochs', _ordered(_epochClock, nextEpoch), {
      'epoch': nextEpoch,
    });
    final activeEpoch = await readEpoch();
    final chunks = await dav.properties(['chunks']);
    final after = await readEvents(before);
    final old = {
      ...before,
      ...after,
    }.values.where((entry) => entry.epoch != activeEpoch);
    final jobs = <(String, String)>{
      for (final entry in old) ('events', '${entry.revision}.json'),
      for (final entry in old) ...entry.payloads,
      for (final chunk in chunks)
        if (_chunkName.firstMatch(chunk.name) case final match?
            when match[1] != activeEpoch)
          ('chunks', chunk.name),
      for (final stage in stages)
        if (_stageName.hasMatch(stage.name)) ('staging', stage.name),
    };
    // Keep event metadata when its blob still needs cleanup so a retry can find it.
    final failed = <(String, String)>{};
    Future<void> remove((String, String) target) async {
      try {
        await dav.remove(target.$1, target.$2);
      } catch (_) {
        failed.add(target);
      }
    }

    await _batch(jobs.where((job) => job.$1 != 'events').toList(), remove);
    await _batch([
      for (final entry in old)
        if (!entry.payloads.any(failed.contains))
          ('events', '${entry.revision}.json'),
    ], remove);
    return failed.map((target) => '${target.$1}/${target.$2}').toList();
  }

  String _ordered(int previous, String id) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final tick = now > previous ? now : previous + 1;
    return '${tick.toString().padLeft(16, '0')}-$id.json';
  }
}

Future<void> _batch<T>(
  List<T> values,
  Future<void> Function(T value) action, {
  bool ignoreMissing = false,
}) async {
  var next = 0;
  await Future.wait(
    List.generate(values.length.clamp(0, 6), (_) async {
      while (next < values.length) {
        final value = values[next++];
        try {
          await action(value);
        } on BridgeError catch (error) {
          if (!ignoreMissing || error.status != 404) rethrow;
        }
      }
    }),
  );
}
