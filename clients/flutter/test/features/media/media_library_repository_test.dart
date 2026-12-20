import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/core/network/server_api.dart';
import 'package:pocketlink_client/features/media/data/media_library_repository.dart';
import 'package:pocketlink_client/features/media/media_library_catalog.dart';

class _MediaPageAdapter implements HttpClientAdapter {
  _MediaPageAdapter(this.pages);

  final List<Map<String, dynamic>> pages;
  final requests = <RequestOptions>[];
  var _nextPage = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (options.path == '/api/storage/volumes') {
      return ResponseBody.fromString(
        jsonEncode({
          'items': [
            {
              'id': 'usb1',
              'name': 'USB 1',
              'available': true,
              'writable': false,
            },
          ],
        }),
        200,
        headers: {Headers.contentTypeHeader: ['application/json']},
      );
    }
    final page = pages[_nextPage++];
    return ResponseBody.fromString(
      jsonEncode(page),
      200,
      headers: {Headers.contentTypeHeader: ['application/json']},
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> _indexedFile({
  required String name,
  required String path,
  String volume = 'internal',
  String mime = 'audio/mpeg',
}) => {
  'volume': volume,
  'path': path,
  'name': name,
  'type': 'file',
  'size': 1024,
  'modified': '2026-11-20T10:00:00.000Z',
  'mime': mime,
  'category': mime.startsWith('video/') ? 'video' : 'music',
};

Map<String, dynamic> _page(List<Map<String, dynamic>> items) => {
  'items': items,
  'status': {
    'state': 'complete',
    'scanned': items.length,
    'skipped': 0,
    'last_completed_at': 1795168800000,
    'file_count': items.length,
    'media_count': items.length,
  },
};

void main() {
  group('MediaLibraryRepository volume filtering', () {
    const internal = IndexedFile(
      volume: 'internal',
      path: 'Music/internal.mp3',
      name: 'internal.mp3',
      type: 'file',
      size: 100,
      modified: '',
      mime: 'audio/mpeg',
    );
    const mountedUsb = IndexedFile(
      volume: 'usb1',
      path: 'Music/usb.mp3',
      name: 'usb.mp3',
      type: 'file',
      size: 100,
      modified: '',
      mime: 'audio/mpeg',
    );
    const detachedUsb = IndexedFile(
      volume: 'usb-c3fd3ec2a271adaa',
      path: 'Music/detached.mp3',
      name: 'detached.mp3',
      type: 'file',
      size: 100,
      modified: '',
      mime: 'audio/mpeg',
    );

    test('retains internal media and only currently mounted volumes', () {
      final result = MediaLibraryRepository.filterAvailableVolumes(
        const [internal, mountedUsb, detachedUsb],
        {'usb1'},
      );

      expect(result.map((item) => item.volume), ['internal', 'usb1']);
    });

    test('fails closed for removable media if volume discovery fails', () {
      final result = MediaLibraryRepository.filterAvailableVolumes(
        const [internal, mountedUsb, detachedUsb],
        null,
      );

      expect(result.map((item) => item.volume), ['internal']);
    });
  });

  group('MediaLibraryRepository', () {
    test('paginates, filters, normalizes volumes and sorts indexed music', () async {
      final firstPage = List.generate(500, (index) {
        final number = 500 - index;
        final name = 'track_${number.toString().padLeft(3, '0')}.mp3';
        return _indexedFile(name: name, path: 'Music/$name');
      });
      final secondPage = [
        _indexedFile(name: 'track_000.mp3', path: 'Music/track_000.mp3'),
        _indexedFile(
          name: 'z_usb.flac',
          path: 'Music/z_usb.flac',
          volume: 'usb1',
          mime: 'audio/flac',
        ),
        _indexedFile(
          name: 'wrong-extension.mp4',
          path: 'Music/wrong-extension.mp4',
        ),
        _indexedFile(
          name: 'wrong-mime.mp3',
          path: 'Music/wrong-mime.mp3',
          mime: 'video/mp4',
        ),
      ];
      final adapter = _MediaPageAdapter([
        _page(firstPage),
        _page(secondPage),
      ]);
      final api = ServerApi(
        baseUrl: 'http://127.0.0.1:8000',
        username: 'admin',
        password: 'secret',
        httpClientAdapter: adapter,
      );

      try {
        final result = await MediaLibraryRepository(
          api: api,
          type: MediaLibraryType.music,
        ).readIndexedMedia();

        expect(result.items, hasLength(502));
        expect(result.items.first.entry.name, 'track_000.mp3');
        expect(result.items[1].entry.name, 'track_001.mp3');
        expect(result.items.last.entry.name, 'z_usb.flac');
        expect(result.items.first.volume, isNull);
        expect(result.items.last.volume, 'usb1');
        expect(result.status.state, 'complete');
        expect(adapter.requests, hasLength(3));
        expect(
          adapter.requests.map((request) => request.path),
          ['/api/index/media', '/api/index/media', '/api/storage/volumes'],
        );
        expect(
          adapter.requests.take(2).map((request) => request.queryParameters['category']),
          everyElement('music'),
        );
        expect(
          adapter.requests.take(2).map((request) => request.queryParameters['q']),
          everyElement(''),
        );
        expect(
          adapter.requests.take(2).map((request) => request.queryParameters['limit']),
          everyElement(500),
        );
        expect(
          adapter.requests.take(2).map((request) => request.queryParameters['offset']),
          [0, 500],
        );
      } finally {
        api.close(force: true);
      }
    });

    test('uses the host result count to avoid requesting an unnecessary page', () async {
      final firstPage = _page(List.generate(
        500,
        (index) => _indexedFile(
          name: 'track_$index.mp3',
          path: 'Music/track_$index.mp3',
        ),
      ));
      firstPage['total_count'] = 500;
      final adapter = _MediaPageAdapter([firstPage]);
      final api = ServerApi(
        baseUrl: 'http://127.0.0.1:8000',
        username: 'admin',
        password: 'secret',
        httpClientAdapter: adapter,
      );

      try {
        final result = await MediaLibraryRepository(
          api: api,
          type: MediaLibraryType.music,
        ).readIndexedMedia();

        expect(result.items, hasLength(500));
        expect(adapter.requests, hasLength(1));
        expect(adapter.requests.single.path, '/api/index/media');
      } finally {
        api.close(force: true);
      }
    });

    test('returns the first indexed snapshot while the host scan is running', () async {
      final firstPage = _page(List.generate(
        500,
        (index) => _indexedFile(
          name: 'track_$index.mp3',
          path: 'Music/track_$index.mp3',
        ),
      ));
      (firstPage['status'] as Map<String, dynamic>)['state'] = 'scanning';
      final adapter = _MediaPageAdapter([
        firstPage,
        _page([
          _indexedFile(name: 'later.mp3', path: 'Music/later.mp3'),
        ]),
      ]);
      final api = ServerApi(
        baseUrl: 'http://127.0.0.1:8000',
        username: 'admin',
        password: 'secret',
        httpClientAdapter: adapter,
      );

      try {
        final result = await MediaLibraryRepository(
          api: api,
          type: MediaLibraryType.music,
        ).readIndexedMedia(stopAfterFirstPageWhileScanning: true);

        expect(result.items, hasLength(500));
        expect(result.status.isScanning, isTrue);
        expect(adapter.requests, hasLength(1));
      } finally {
        api.close(force: true);
      }
    });

    test('filters index entries for removable volumes that are no longer mounted', () async {
      final adapter = _MediaPageAdapter([
        _page([
          _indexedFile(name: 'internal.mp3', path: 'Music/internal.mp3'),
          _indexedFile(
            name: 'detached.mp3',
            path: 'Music/detached.mp3',
            volume: 'usb-c3fd3ec2a271adaa',
          ),
        ]),
      ]);
      final api = ServerApi(
        baseUrl: 'http://127.0.0.1:8000',
        username: 'admin',
        password: 'secret',
        httpClientAdapter: adapter,
      );

      try {
        final result = await MediaLibraryRepository(
          api: api,
          type: MediaLibraryType.music,
        ).readIndexedMedia();

        expect(result.items.map((item) => item.entry.name), ['internal.mp3']);
        expect(
          adapter.requests.map((request) => request.path),
          ['/api/index/media', '/api/storage/volumes'],
        );
      } finally {
        api.close(force: true);
      }
    });

    test('uses persisted index tags without requesting the legacy music catalog', () async {
      final track = _indexedFile(name: 'song.mp3', path: 'Music/song.mp3')
        ..addAll({
          'title': 'Persisted Title',
          'artist': 'Persisted Artist',
          'album': 'Persisted Album',
          'duration_ms': 187000,
          'metadata_scanned': true,
        });
      final adapter = _MediaPageAdapter([_page([track])]);
      final api = ServerApi(
        baseUrl: 'http://127.0.0.1:8000',
        username: 'admin',
        password: 'secret',
        httpClientAdapter: adapter,
      );

      try {
        final result = await MediaLibraryRepository(
          api: api,
          type: MediaLibraryType.music,
        ).readIndexedMedia();

        expect(result.items.single.title, 'Persisted Title');
        expect(result.items.single.artist, 'Persisted Artist');
        expect(result.items.single.album, 'Persisted Album');
        expect(result.items.single.durationMs, 187000);
        expect(adapter.requests, hasLength(1));
        expect(adapter.requests.single.path, '/api/index/media');
      } finally {
        api.close(force: true);
      }
    });

    test('searches embedded title, artist and album metadata after indexing', () async {
      final firstTrack = _indexedFile(
        name: 'track_001.mp3',
        path: 'Music/track_001.mp3',
      )..addAll({
          'title': 'Midnight City',
          'artist': 'M83',
          'album': 'Hurry Up, We Are Dreaming',
          'duration_ms': 243000,
          'metadata_scanned': true,
        });
      final secondTrack = _indexedFile(
        name: 'track_002.mp3',
        path: 'Music/track_002.mp3',
      )..addAll({
          'title': 'Outro',
          'artist': 'M83',
          'album': 'Hurry Up, We Are Dreaming',
          'metadata_scanned': true,
        });
      final adapter = _MediaPageAdapter([
        _page([firstTrack, secondTrack]),
      ]);
      final api = ServerApi(
        baseUrl: 'http://127.0.0.1:8000',
        username: 'admin',
        password: 'secret',
        httpClientAdapter: adapter,
      );

      try {
        final result = await MediaLibraryRepository(
          api: api,
          type: MediaLibraryType.music,
        ).readIndexedMedia(query: 'midnight city');

        expect(result.items, hasLength(1));
        expect(result.items.single.title, 'Midnight City');
        expect(result.items.single.artist, 'M83');
        expect(adapter.requests, hasLength(1));
        expect(adapter.requests.single.path, '/api/index/media');
        expect(adapter.requests.first.queryParameters['q'], 'midnight city');
      } finally {
        api.close(force: true);
      }
    });

    test('uses the video category and preserves compatible container MIME files', () async {
      final adapter = _MediaPageAdapter([
        _page([
          _indexedFile(
            name: 'clip.mp4',
            path: 'Movies/clip.mp4',
            mime: 'video/mp4',
          ),
          _indexedFile(
            name: 'legacy.mkv',
            path: 'Movies/legacy.mkv',
            mime: 'application/octet-stream',
          ),
          _indexedFile(
            name: 'song.mp3',
            path: 'Music/song.mp3',
            mime: 'audio/mpeg',
          ),
        ]),
      ]);
      final api = ServerApi(
        baseUrl: 'http://127.0.0.1:8000',
        username: 'admin',
        password: 'secret',
        httpClientAdapter: adapter,
      );

      try {
        final result = await MediaLibraryRepository(
          api: api,
          type: MediaLibraryType.video,
        ).readIndexedMedia();

        expect(result.items.map((item) => item.entry.name), [
          'clip.mp4',
          'legacy.mkv',
        ]);
        expect(adapter.requests.single.queryParameters['category'], 'video');
      } finally {
        api.close(force: true);
      }
    });

    test('stops paging when the owning screen is no longer active', () async {
      final adapter = _MediaPageAdapter([
        _page(List.generate(
          500,
          (index) => _indexedFile(
            name: 'track_$index.mp3',
            path: 'Music/track_$index.mp3',
          ),
        )),
        _page([
          _indexedFile(name: 'next.mp3', path: 'Music/next.mp3'),
        ]),
      ]);
      final api = ServerApi(
        baseUrl: 'http://127.0.0.1:8000',
        username: 'admin',
        password: 'secret',
        httpClientAdapter: adapter,
      );

      var continuationChecks = 0;
      try {
        final result = await MediaLibraryRepository(
          api: api,
          type: MediaLibraryType.music,
        ).readIndexedMedia(shouldContinue: () => ++continuationChecks == 1);

        expect(result.items, isEmpty);
        expect(adapter.requests, hasLength(1));
      } finally {
        api.close(force: true);
      }
    });
  });
}
