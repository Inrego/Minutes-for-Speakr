// SpeakrApi.getRecording: prefers the unofficial /api/recordings/{id} route
// and falls back to the documented /api/v1/recordings/{id} when that route
// does not answer with JSON (issue #14).

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:speakr_app/api/speakr_api.dart';

typedef _Reply = ({int status, String body, String contentType});

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter({required this.root, required this.v1});

  final _Reply root;
  final _Reply v1;
  final List<String> calls = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final isRoot = options.extra['useRootApi'] == true;
    calls.add(isRoot ? 'root' : 'v1');
    final r = isRoot ? root : v1;
    return ResponseBody.fromString(
      r.body,
      r.status,
      headers: {
        Headers.contentTypeHeader: [r.contentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

_Reply _json(Object body, {int status = 200}) =>
    (status: status, body: jsonEncode(body), contentType: 'application/json');

const _Reply _html = (
  status: 200,
  body: '<!doctype html><html><body>Login</body></html>',
  contentType: 'text/html; charset=utf-8',
);

(SpeakrApi, _FakeAdapter) _api({required _Reply root, required _Reply v1}) {
  final adapter = _FakeAdapter(root: root, v1: v1);
  final dio = Dio(BaseOptions(baseUrl: 'https://speakr.example/api/v1'))
    ..httpClientAdapter = adapter;
  return (SpeakrApi(dio), adapter);
}

void main() {
  test('uses the root detail endpoint when it answers with JSON', () async {
    final (api, adapter) = _api(
      root: _json({'id': 7, 'title': 'Root', 'transcription': '[]'}),
      v1: _json({'id': 7, 'title': 'V1'}),
    );

    final r = await api.getRecording(7);

    expect(r.title, 'Root');
    expect(adapter.calls, ['root']);
  });

  test('falls back to v1 when the root endpoint returns HTML', () async {
    final (api, adapter) = _api(
      root: _html,
      v1: _json({'id': 7, 'title': 'V1', 'summary': 'S'}),
    );

    final r = await api.getRecording(7);

    expect(r.title, 'V1');
    expect(r.summary, 'S');
    expect(adapter.calls, ['root', 'v1']);
  });

  test('falls back to v1 when the root endpoint is missing', () async {
    final (api, adapter) = _api(
      root: (status: 404, body: 'Not Found', contentType: 'text/html'),
      v1: _json({'id': 7, 'title': 'V1'}),
    );

    final r = await api.getRecording(7);

    expect(r.title, 'V1');
    expect(adapter.calls, ['root', 'v1']);
  });

  test('reports the v1 error when both endpoints fail', () async {
    final (api, _) = _api(
      root: _html,
      v1: _json({'error': 'Recording not found'}, status: 404),
    );

    await expectLater(
      api.getRecording(7),
      throwsA(
        isA<SpeakrApiException>()
            .having((e) => e.statusCode, 'statusCode', 404)
            .having((e) => e.message, 'message', 'Recording not found'),
      ),
    );
  });

  test('a non-JSON body is reported as such, not as a network error',
      () async {
    final (api, _) = _api(root: _html, v1: _html);

    await expectLater(
      api.getRecording(7),
      throwsA(
        isA<SpeakrApiException>().having(
          (e) => e.message,
          'message',
          'Unexpected response from server (not JSON)',
        ),
      ),
    );
  });
}
