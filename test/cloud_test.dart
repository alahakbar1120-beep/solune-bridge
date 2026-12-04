import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:solune_bridge/src/bridge.dart';
import 'package:solune_bridge/src/cloud_space.dart';
import 'package:solune_bridge/src/local_store.dart';
import 'package:solune_bridge/src/model.dart';
import 'package:solune_bridge/src/webdav.dart';

import 'dav_fixture.dart';

class TestStore extends LocalStore {
  TestStore(super.root);
  Account? saved;

  @override
  Future<Account?> readAccount() async => saved;
  @override
  Future<void> saveAccount(Account account) async => saved = account;
  @override
  Future<void> removeAccount() async => saved = null;
  @override
  Future<Directory> downloads(String? preferred) async =>
      Directory(preferred ?? '${root.path}/downloads');
}

Future<void> finished(Transfer transfer) async {
  await until(() => !transfer.active);
}

Future<void> until(bool Function() ready) async {
  final deadline = DateTime.now().add(const Duration(seconds: 12));
  while (!ready() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(ready(), isTrue);
}

void main() {
  late DavFixture remote;
  late Directory directory;
  setUp(() async {
    remote = await DavFixture.start();
    directory = await Directory.systemTemp.createTemp('solune-tests-');
  });
  tearDown(() async {
    await remote.close();
    await directory.delete(recursive: true);
  });

  test(
    'credentials, missing folder, safe creation and out-of-scope paths',
    () async {
      final bad = remote.client(
        const Account('integration@example.test', 'wrong'),
      );
      addTearDown(bad.close);
      await expectLater(
        bad.connect(),
        throwsA(isA<BridgeError>().having((e) => e.status, 'status', 401)),
      );
      final dav = remote.client();
      addTearDown(dav.close);
      remote.folders.remove(DavFixture.root);
      await expectLater(
        dav.connect(),
        throwsA(isA<BridgeError>().having((e) => e.status, 'status', 404)),
      );
      expect(remote.writes, isEmpty);
      await dav.connect(create: true);
      expect(remote.folders, contains(DavFixture.root));
      for (final name in [
        '../unrelated',
        '%2e%2e',
        '%2foutside',
        r'..\other',
      ]) {
        await expectLater(
          dav.remove('events', name),
          throwsA(isA<BridgeError>()),
        );
      }
      await expectLater(
        dav.remove('other', newId()),
        throwsA(isA<BridgeError>()),
      );
      remote.redirectFrom = remote.internal('events', 'read.json');
      await expectLater(
        dav.readJson('events', 'read.json'),
        throwsA(isA<BridgeError>().having((e) => e.status, 'status', 302)),
      );
      expect(
        remote.writes.every((path) => path.startsWith(DavFixture.root)),
        isTrue,
      );
    },
  );

  test('streaming large transfer, cancellation, digest, and retry', () async {
    final dav = remote.client();
    addTearDown(dav.close);
    await dav.connect();
    final source = File('${directory.path}/большой.bin');
    final writer = source.openWrite();
    final chunk = List.generate(128 * 1024, (index) => index % 251);
    for (var i = 0; i < 40; i++) {
      writer.add(chunk);
      await writer.flush();
    }
    await writer.close();
    final size = await source.length();
    final cancelled = TransferCancel();
    await expectLater(
      dav.upload(source, newId(), size, cancelled, (_) => cancelled.cancel()),
      throwsA(isA<BridgeError>()),
    );
    expect(await dav.properties(['blobs']), isEmpty);
    final id = newId();
    final hash = await dav.upload(source, id, size, TransferCancel(), (_) {});
    final entry = Entry(
      id: id,
      revision: newId(),
      epoch: initialEpoch,
      name: 'большой.bin',
      kind: EntryKind.file,
      created: DateTime.now(),
      modified: DateTime.now(),
      device: 'Windows',
      blob: id,
      size: size,
      sha256: hash,
    );
    final output = File('${directory.path}/output.bin');
    await dav.download(entry, output, TransferCancel(), (_) {});
    expect(await output.length(), size);
    final path = remote.internal('blobs', id);
    remote.contents[path]![2] ^= 1;
    await expectLater(
      dav.download(entry, output, TransferCancel(), (_) {}),
      throwsA(
        isA<BridgeError>().having(
          (e) => e.message,
          'digest error',
          contains('целостности'),
        ),
      ),
    );
    remote.contents[path]![2] ^= 1;
    await dav.download(entry, output, TransferCancel(), (_) {});
    expect(await source.exists(), isTrue);
  });

  test(
    'large upload reuses completed parts and download resumes with Range',
    () async {
      final store = TestStore(directory);
      final bridge = Bridge(store, client: remote.client);
      addTearDown(bridge.dispose);
      await bridge.connect(DavFixture.account);
      await bridge.refresh();
      final size = 2 * uploadPartSize + 65536;
      final source = File('${directory.path}/large.bin');
      final writer = source.openWrite();
      final bytes = Uint8List(65536)..[0] = 161;
      for (var offset = 0; offset < size; offset += bytes.length) {
        bytes[1] = offset ~/ uploadPartSize;
        writer.add(bytes);
        await writer.flush();
      }
      await writer.close();

      remote.rejectPut = (path) =>
          path.contains('/sb-chunks-v1/') && path.endsWith('-1');
      final concurrentPuts = Completer<void>();
      var activePuts = 0;
      remote.beforePut = (size) async {
        if (size != uploadPartSize && size != 65536) return;
        activePuts++;
        if (activePuts == 3 && !concurrentPuts.isCompleted) {
          concurrentPuts.complete();
        }
        await concurrentPuts.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
        activePuts--;
      };
      bridge.upload(source, 'large.bin');
      final upload = bridge.transfers.values.single;
      await finished(upload);
      expect(upload.status, TransferStatus.failed);
      expect(concurrentPuts.isCompleted, isTrue);
      expect(bridge.entries, isEmpty);
      final firstPart = remote.contents.keys.singleWhere(
        (path) => path.endsWith('-0'),
      );
      final lastPart = remote.contents.keys.singleWhere(
        (path) => path.endsWith('-2'),
      );
      remote.rejectPut = null;
      remote.beforePut = null;
      final restarted = Bridge(store, client: remote.client);
      addTearDown(restarted.dispose);
      await restarted.initialize();
      await restarted.refresh();
      restarted.upload(source, 'large.bin');
      final resumedUpload = restarted.transfers.values.single;
      await finished(resumedUpload);
      expect(
        resumedUpload.status,
        TransferStatus.done,
        reason: resumedUpload.error,
      );
      expect(remote.writes.where((path) => path == firstPart), hasLength(1));
      expect(remote.writes.where((path) => path == lastPart), hasLength(1));
      final entry = restarted.entries.single;
      expect(entry.chunked, isTrue);

      final partial = store.partialDownload(
        DavFixture.account,
        entry,
        await store.downloads(null),
      );
      await partial.parent.create(recursive: true);
      final client = remote.client();
      addTearDown(client.close);
      final cancel = TransferCancel();
      await expectLater(
        client.download(
          entry,
          partial,
          cancel,
          (_) => cancel.cancel(),
          resume: true,
        ),
        throwsA(isA<BridgeError>()),
      );
      final prefix = await partial.length();
      expect(prefix, inExclusiveRange(0, uploadPartSize));

      final receiver = Bridge(store, client: remote.client);
      addTearDown(receiver.dispose);
      await receiver.initialize();
      await receiver.refresh();
      final concurrentGets = Completer<void>();
      var activeGets = 0;
      remote.beforeGet = (path) async {
        if (!path.contains('/sb-chunks-v1/')) return;
        activeGets++;
        if (activeGets == 3 && !concurrentGets.isCompleted) {
          concurrentGets.complete();
        }
        await concurrentGets.future.timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
        activeGets--;
      };
      final resumed = receiver.download(receiver.entries.single);
      await finished(resumed);
      expect(resumed.status, TransferStatus.done, reason: resumed.error);
      expect(concurrentGets.isCompleted, isTrue);
      expect(remote.ranges, contains('bytes=$prefix-'));
      expect(await (await receiver.cachedFile(entry))!.length(), size);

      remote.failDelete = firstPart;
      await bridge.delete(entry);
      await bridge.refresh();
      expect(bridge.entries, isEmpty);
      expect(remote.contents, contains(firstPart));
      expect(bridge.syncError, contains('очищается'));
      remote.failDelete = null;
      await bridge.refresh();
      expect(remote.contents, isNot(contains(firstPart)));
      expect(bridge.syncError, isNull);
    },
  );

  test('Windows upload mode sends one part at a time', () async {
    final dav = WebDav.forTest(
      Uri.http('127.0.0.1:${remote.server.port}', DavFixture.root),
      DavFixture.account,
      sequentialUploads: true,
    );
    addTearDown(dav.close);
    await dav.connect(create: true);
    final source = File('${directory.path}/sequential.bin');
    final file = await source.open(mode: FileMode.write);
    await file.truncate(uploadPartSize + 16);
    await file.close();
    var active = 0;
    var peak = 0;
    remote.beforePut = (_) async {
      active++;
      if (active > peak) peak = active;
      await Future<void>.delayed(const Duration(milliseconds: 150));
      active--;
    };
    final state = ChunkedUpload(newId(), newId(), newId(), await source.stat());
    await dav.uploadChunks(
      source,
      state,
      TransferCancel(),
      (_) {},
      () async {},
    );
    expect(peak, 1);
    expect(remote.contents.length, 2);
  });

  test('two clients synchronize uploads, text branches, rename, policy and reconnect', () async {
    final firstStore = TestStore(
      await Directory('${directory.path}/windows').create(),
    );
    final secondStore = TestStore(
      await Directory('${directory.path}/android').create(),
    );
    final first = Bridge(firstStore, client: remote.client);
    final second = Bridge(secondStore, client: remote.client);
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    await first.initialize();
    await second.initialize();
    await first.connect(DavFixture.account);
    await second.connect(DavFixture.account);
    await first.refresh();
    await second.refresh();
    final one = await File('${directory.path}/один.apk')
        .writeAsString('APK sample');
    final two = await File('${directory.path}/два.bin').writeAsString('second');
    remote.failNextPut = true;
    first.upload(one, 'пересылка.apk');
    first.upload(one, 'пересылка.apk');
    first.upload(two, 'два.bin');
    expect(first.transfers.length, 2);
    await Future.wait(first.transfers.values.map(finished));
    final failed = first.transfers.values.singleWhere(
      (transfer) => transfer.status == TransferStatus.failed,
    );
    first.retry(failed);
    for (final transfer in first.transfers.values) {
      await finished(transfer);
      expect(transfer.status, TransferStatus.done, reason: transfer.error);
    }
    await second.refresh();
    expect(second.entries.length, 2);
    final apk = second.entries.firstWhere((item) => item.name.endsWith('.apk'));
    final downloading = second.download(apk);
    await finished(downloading);
    expect(await (await second.cachedFile(apk))!.readAsString(), 'APK sample');
    await second.rename(apk, 'Проверка кириллицы.apk');
    await first.refresh();
    expect(
      first.entries.map((entry) => entry.name),
      contains('Проверка кириллицы.apk'),
    );

    final base = await first.saveText(
      Draft(newId(), 'Заметка', 'Початок 🌉', null),
    );
    await second.refresh();
    final a = Draft(newId(), 'Заметка', 'Зміни Windows', base);
    final b = Draft(newId(), 'Заметка', 'Зміни Android', base);
    await first.saveDraft(a);
    expect(
      (await firstStore.readDraft(DavFixture.account, a.id))?.body,
      a.body,
    );
    await Future.wait([first.saveText(a), second.saveText(b)]);
    await first.refresh();
    final notes = first.entries.where((entry) => entry.id == base.id).toList();
    expect(notes.map((entry) => entry.body), unorderedEquals([a.body, b.body]));
    await Future.wait([
      first.changePolicy('fileDays', 7),
      second.changePolicy('cleanup', true),
    ]);
    await first.refresh();
    expect(first.policy.fileDays, 7);
    expect(first.policy.cleanup, isTrue);

    final restarted = Bridge(firstStore, client: remote.client);
    addTearDown(restarted.dispose);
    await restarted.initialize();
    expect(restarted.account?.email, DavFixture.account.email);
    expect(restarted.entries.map((entry) => entry.body), contains(a.body));
    await restarted.disconnect();
    expect(firstStore.saved, isNull);
  });

  test(
    'both clients poll for new files while another upload is running',
    () async {
      final first = Bridge(
        TestStore(Directory('${directory.path}/first')),
        client: remote.client,
      );
      final second = Bridge(
        TestStore(Directory('${directory.path}/second')),
        client: remote.client,
      );
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      await first.connect(DavFixture.account, create: true);
      await second.connect(DavFixture.account);
      await Future.wait([first.refresh(), second.refresh()]);
      final slow = await File('${directory.path}/slow.bin')
          .writeAsBytes(Uint8List(4096));
      final fast = await File('${directory.path}/fast.png')
          .writeAsString('photo');
      final other = await File('${directory.path}/fast.txt')
          .writeAsString('text');
      final started = Completer<void>();
      final release = Completer<void>();
      remote.beforePut = (bytes) async {
        if (bytes != 4096) return;
        started.complete();
        await release.future;
      };
      try {
        first.upload(slow, 'slow.bin');
        await started.future.timeout(const Duration(seconds: 4));
        first.upload(fast, 'fast.png');
        second.upload(other, 'fast.txt');
        await until(
          () =>
              first.entries.any((entry) => entry.name == 'fast.txt') &&
              second.entries.any((entry) => entry.name == 'fast.png'),
        );
        expect(first.transfers.values.first.status, TransferStatus.running);
        expect(
          second.transfers.keys.where((key) => key.startsWith('down:')),
          isEmpty,
        );
      } finally {
        release.complete();
        await finished(first.transfers.values.first);
      }
    },
  );

  test(
    'upload retries after connectivity returns even with auto refresh off',
    () async {
      final bridge = Bridge(TestStore(directory), client: remote.client);
      addTearDown(bridge.dispose);
      await bridge.connect(DavFixture.account, create: true);
      await bridge.refresh();
      await bridge.setPersonal('syncSeconds', 0);
      final file = await File('${directory.path}/retry.bin')
          .writeAsString('retry');
      remote.offline = true;
      bridge.upload(file, 'retry.bin');
      final transfer = bridge.transfers.values.single;
      await finished(transfer);
      expect(transfer.status, TransferStatus.waitingConnection);
      expect(bridge.entries, isEmpty);
      remote.offline = false;
      await until(() => transfer.status == TransferStatus.done);
      expect(bridge.entries.single.name, 'retry.bin');
    },
  );

  test(
    'downloads use category folders and preserve files with the same name',
    () async {
      final bridge = Bridge(TestStore(directory), client: remote.client);
      addTearDown(bridge.dispose);
      await bridge.connect(DavFixture.account, create: true);
      await bridge.refresh();
      final photoFolder = await Directory('${directory.path}/photos').create();
      final generalFolder = Directory('${directory.path}/general');
      final textFolder = Directory('${directory.path}/notes');
      await bridge.setPersonal('photoFolder', photoFolder.path);
      await bridge.setPersonal('textFolder', textFolder.path);
      await bridge.setPersonal('downloadFolder', generalFolder.path);
      expect(
        (await bridge.downloadFolderForName('archive.zip')).path,
        generalFolder.path,
      );
      expect(
        (await bridge.downloadFolderForName('Note.TXT')).path,
        textFolder.path,
      );
      final existing = await File('${photoFolder.path}/Photo.PNG')
          .writeAsString('existing');
      final source = await File('${directory.path}/source.png')
          .writeAsString('new image');
      bridge.upload(source, 'Photo.PNG');
      await finished(bridge.transfers.values.single);
      final entry = bridge.entries.single;
      final [local, concurrent] = await Future.wait([
        bridge.ensureDownloaded(entry, verifyContents: false),
        bridge.ensureDownloaded(entry, verifyContents: false),
      ]);
      expect(concurrent.path, local.path);
      bridge.sessionDownloads.clear();
      expect(
        (await bridge.cachedFile(entry, verifyContents: false))?.path,
        local.path,
      );
      expect(await local.readAsString(), 'new image');
      expect(await existing.readAsString(), 'existing');
      if (Platform.isWindows) {
        expect(local.path, '${photoFolder.path}\\Photo (1).PNG');
      }
      final moved = await local.rename('${local.path}.moved');
      final replacement = await bridge.ensureDownloaded(
        entry,
        verifyContents: false,
      );
      expect(await replacement.readAsString(), 'new image');
      expect(await moved.readAsString(), 'new image');
    },
  );

  test('rename, delete and save text are visible before Koofr confirms and roll back on failure', () async {
    final bridge = Bridge(TestStore(directory), client: remote.client);
    addTearDown(bridge.dispose);
    await bridge.connect(DavFixture.account, create: true);
    await bridge.refresh();
    final original = await bridge.saveText(
      Draft(newId(), 'Original', 'Body', null),
    );
    await bridge.refresh();

    remote.failNextPut = true;
    final rename = bridge.rename(original, 'Renamed');
    expect(bridge.entries.single.name, 'Renamed');
    expect(bridge.isPending(bridge.entries.single), isTrue);
    await expectLater(rename, throwsA(isA<BridgeError>()));
    expect(bridge.entries.single.name, 'Original');

    remote.failNextPut = true;
    final deleting = bridge.delete(original);
    expect(bridge.entries, isEmpty);
    await expectLater(deleting, throwsA(isA<BridgeError>()));
    expect(bridge.entries.single.name, 'Original');

    remote.failNextPut = true;
    final saving = bridge.saveText(Draft(newId(), 'Second', 'Text', null));
    expect(bridge.entries.map((entry) => entry.name), contains('Second'));
    await expectLater(saving, throwsA(isA<BridgeError>()));
    expect(bridge.entries.single.name, 'Original');
  });

  test('purge rotates epoch, preserves unrelated files and retries partial failure', () async {
    final dav = remote.client();
    addTearDown(dav.close);
    await dav.connect();
    final space = CloudSpace(dav);
    final id = newId();
    final source = await File('${directory.path}/one').writeAsString('data');
    final hash = await dav.upload(source, id, 4, TransferCancel(), (_) {});
    final old = Entry(
      id: id,
      revision: newId(),
      epoch: initialEpoch,
      name: 'one',
      kind: EntryKind.file,
      created: DateTime.now(),
      modified: DateTime.now(),
      device: 'Android',
      blob: id,
      sha256: hash,
      size: 4,
    );
    await space.publish(old);
    remote.contents['/dav/Koofr/unrelated'] = [1, 2];
    remote.contents['${DavFixture.root}unrelated'] = [3, 4];
    remote.failDelete = remote.internal('blobs', id);
    expect(await space.clear(), ['blobs/$id']);
    expect(await space.readEpoch(), isNot(initialEpoch));
    expect(
      currentEntries((await space.readEvents({})).values, space.epoch),
      isEmpty,
    );
    await expectLater(
      space.publish(old.next('Windows')),
      throwsA(isA<BridgeError>()),
    );
    remote.failDelete = null;
    expect(await space.clear(), isEmpty);
    expect(await space.readEvents({}), isEmpty);
    expect(remote.contents['/dav/Koofr/unrelated'], [1, 2]);
    expect(remote.contents['${DavFixture.root}unrelated'], [3, 4]);
  });
}
