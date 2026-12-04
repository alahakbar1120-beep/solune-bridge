import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:solune_bridge/src/model.dart';
import 'package:solune_bridge/src/webdav.dart';

class DavFixture {
  DavFixture._(this.server);
  static const account = Account(
    'integration@example.test',
    'fixture-app-password',
  );
  static const root = '/dav/Koofr/Solune Bridge/';
  static const _authorization =
      'Basic aW50ZWdyYXRpb25AZXhhbXBsZS50ZXN0OmZpeHR1cmUtYXBwLXBhc3N3b3Jk';
  final HttpServer server;
  final folders = <String>{'/dav/Koofr/', root};
  final contents = <String, List<int>>{};
  final writes = <String>[];
  final ranges = <String>[];
  bool failNextPut = false;
  bool offline = false;
  Future<void> Function(int bytes)? beforePut;
  Future<void> Function(String path)? beforeGet;
  bool Function(String)? rejectPut;
  String? failDelete;
  String? redirectFrom;

  static Future<DavFixture> start() async {
    final fixture = DavFixture._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    fixture.server.listen((request) => unawaited(fixture._handle(request)));
    return fixture;
  }

  WebDav client([Account candidate = account]) =>
      WebDav.forTest(Uri.http('127.0.0.1:${server.port}', root), candidate);
  String internal(String folder, String name) => '${root}sb-$folder-v1/$name';

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    final path = '/${request.uri.pathSegments.join('/')}';
    try {
      final body = await request.fold(
        BytesBuilder(copy: false),
        (all, chunk) => all..add(chunk),
      );
      if (request.headers.value(HttpHeaders.authorizationHeader) !=
          _authorization) {
        response.statusCode = 401;
        return;
      }
      if (offline) {
        response.statusCode = 503;
        return;
      }
      if (redirectFrom == path) {
        response.statusCode = 302;
        response.headers.set('location', '/dav/Koofr/unrelated');
        return;
      }
      switch (request.method) {
        case 'MKCOL':
          writes.add(path);
          response.statusCode = folders.add(path) ? 201 : 405;
        case 'PROPFIND':
          if (!folders.contains(path)) {
            response.statusCode = 404;
            return;
          }
          response.statusCode = 207;
          response.headers.contentType = ContentType(
            'application',
            'xml',
            charset: 'utf-8',
          );
          final children = contents.keys.where(
            (key) =>
                key.startsWith(path) &&
                !key.substring(path.length).contains('/'),
          );
          response.write('<d:multistatus xmlns:d="DAV:">');
          response.write(_properties(path, collection: true));
          if (request.headers.value('depth') == '1') {
            for (final child in children) {
              response.write(_properties(child));
            }
            response.write(_properties('/dav/Koofr/unrelated'));
            response.write(_properties('${path}unexpected/other-folder'));
          }
          response.write('</d:multistatus>');
        case 'PUT':
          await beforePut?.call(body.length);
          writes.add(path);
          if (failNextPut || rejectPut?.call(path) == true) {
            failNextPut = false;
            response.statusCode = 507;
          } else {
            contents[path] = body.takeBytes();
            response.statusCode = 201;
          }
        case 'MOVE':
          final target = Uri.parse(request.headers.value('destination')!);
          final targetPath = '/${target.pathSegments.join('/')}';
          writes.add(targetPath);
          final bytes = contents[path];
          if (bytes == null) {
            response.statusCode = 404;
          } else if (contents.containsKey(targetPath)) {
            response.statusCode = 412;
          } else {
            contents[targetPath] = bytes;
            contents.remove(path);
            response.statusCode = 201;
          }
        case 'GET' || 'HEAD':
          if (request.method == 'GET') await beforeGet?.call(path);
          final value = contents[path];
          if (value == null) {
            response.statusCode = 404;
          } else {
            final range = request.headers.value(HttpHeaders.rangeHeader);
            if (request.method == 'GET' && range != null) {
              ranges.add(range);
              final start = int.parse(
                RegExp(r'^bytes=(\d+)-$').firstMatch(range)![1]!,
              );
              response.statusCode = 206;
              response.headers.set(
                HttpHeaders.contentRangeHeader,
                'bytes $start-${value.length - 1}/${value.length}',
              );
              response.contentLength = value.length - start;
              response.add(value.sublist(start));
            } else {
              response.statusCode = 200;
              response.contentLength = value.length;
              if (request.method == 'GET') response.add(value);
            }
          }
        case 'DELETE':
          writes.add(path);
          response.statusCode = failDelete == path
              ? 503
              : contents.remove(path) == null
              ? 404
              : 204;
        default:
          response.statusCode = 405;
      }
    } on HttpException {
      // The client cancelled a stream.
    } finally {
      try {
        await response.close();
      } catch (_) {
        // The client cancelled a stream.
      }
    }
  }

  String _properties(String path, {bool collection = false}) {
    final href = path.split('/').map(Uri.encodeComponent).join('/');
    return '<d:response><d:href>${const HtmlEscape().convert(href)}</d:href>'
        '<d:propstat><d:prop><d:resourcetype>${collection ? '<d:collection/>' : ''}'
        '</d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>'
        '</d:response>';
  }

  Future<void> close() => server.close(force: true);
}
