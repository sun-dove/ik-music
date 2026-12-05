import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/video_app/data/netease_cover_request.dart';
import 'package:mconnect/video_app/ui/video_shell.dart';

Future<Uint8List> _imageBytes(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawColor(const Color(0xff11877f), BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return bytes!.buffer.asUint8List();
}

class _ImageHttpOverrides extends HttpOverrides {
  _ImageHttpOverrides(this.port);

  final int port;
  final requests = <Uri>[];
  final clients = <HttpClient>[];

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    clients.add(client);
    return _RedirectImageClient(client, port, requests);
  }

  void close() {
    for (final client in clients) {
      client.close(force: true);
    }
  }
}

class _RedirectImageClient implements HttpClient {
  _RedirectImageClient(this.client, this.port, this.requests);

  final HttpClient client;
  final int port;
  final List<Uri> requests;

  @override
  set connectionTimeout(Duration? value) => client.connectionTimeout = value;

  @override
  set userAgent(String? value) => client.userAgent = value;

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    requests.add(url);
    return client.getUrl(
      Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: port,
        path: url.path,
        query: url.query,
      ),
    );
  }

  @override
  void close({bool force = false}) => client.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late HttpServer server;
  late HttpClient client;
  late HttpOverrides? previousOverrides;
  final images = <String, Uint8List>{};
  final requestCounts = <String, int>{};
  final requestHeaders = <({List<String> userAgents, String? referer})>[];
  const preview = bool.fromEnvironment('IK_COVER_THUMBNAIL_PREVIEW');
  const platforms = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.windows,
  });

  setUpAll(() async {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    images['/square'] = await _imageBytes(2048, 2048);
    images['/landscape'] = await _imageBytes(2048, 1024);
    images['/portrait'] = await _imageBytes(1024, 2048);
    images['/small'] = await _imageBytes(32, 16);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) {
      requestCounts.update(
        request.uri.path,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
      requestHeaders.add((
        userAgents: request.headers[HttpHeaders.userAgentHeader] ?? [],
        referer: request.headers.value(HttpHeaders.refererHeader),
      ));
      request.response.persistentConnection = false;
      final bytes = images[request.uri.path];
      if (bytes == null) {
        request.response.statusCode = HttpStatus.notFound;
      } else {
        request.response.contentLength = bytes.length;
        request.response.add(bytes);
      }
      unawaited(request.response.close());
    });
  });

  tearDown(() {
    requestCounts.clear();
    requestHeaders.clear();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  tearDownAll(() async {
    debugNetworkImageHttpClientProvider = null;
    await server.close(force: true);
    HttpOverrides.global = previousOverrides;
  });

  Future<ImageProvider> mount(
    WidgetTester tester, {
    String path = '/square',
    double size = 40,
    double dpr = 3,
    bool decode = true,
    String? url,
    bool netease = false,
  }) async {
    client = (await tester.runAsync(() async => HttpClient()))!;
    debugNetworkImageHttpClientProvider = () => client;
    addTearDown(() => debugNetworkImageHttpClientProvider = null);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(devicePixelRatio: dpr),
          child: Center(
            child: VideoCover(
              url: url ?? 'http://127.0.0.1:${server.port}$path',
              size: size,
              decodeAtDisplaySize: decode,
              neteaseImageCompatibility: netease,
            ),
          ),
        ),
      ),
    );
    for (var attempt = 0; attempt < 50; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (find.byIcon(Icons.music_note_rounded).evaluate().isNotEmpty ||
          tester.widget<RawImage>(find.byType(RawImage)).image != null) {
        break;
      }
    }
    debugNetworkImageHttpClientProvider = null;
    client.close(force: true);
    await tester.pump();
    return tester.widget<Image>(find.byType(Image)).image;
  }

  testWidgets('封面缺省行为受独立预览开关控制', (tester) async {
    final provider = await mount(tester, decode: false);
    final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
    expect(image.width, preview ? 120 : 2048);
    expect(image.height, preview ? 120 : 2048);
    expect(provider is NetworkImage, !preview);
    expect(tester.getSize(find.byType(VideoCover)), const Size(40, 40));
  });

  testWidgets('同一2048封面40dp在1倍与3倍密度按物理尺寸解码', (tester) async {
    for (final dpr in [1.0, 3.0]) {
      await mount(tester, dpr: dpr);
      final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
      expect(image.width, (40 * dpr).toInt());
      expect(image.height, (40 * dpr).toInt());
      expect(image.width * image.height * 4, dpr == 1 ? 6400 : 57600);
    }
  });

  testWidgets('播放进度连续重建时同一封面每一帧都保留且只请求一次', (tester) async {
    final original = await mount(tester);
    final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
    for (var frame = 0; frame < 12; frame++) {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 3),
            child: Center(
              child: VideoCover(
                url: 'http://127.0.0.1:${server.port}/square',
                size: 40,
                decodeAtDisplaySize: true,
              ),
            ),
          ),
        ),
      );
      expect(
        tester.widget<RawImage>(find.byType(RawImage)).image,
        same(image),
        reason: '第${frame + 1}次重建不能清空已解码封面',
      );
      final current = tester.widget<Image>(find.byType(Image)).image;
      expect(current, original);
      expect(current.hashCode, original.hashCode);
    }
    expect(requestCounts['/square'], 1);
  }, variant: platforms);

  testWidgets('返回已有封面页面时同步复用缓存且更换歌曲正常更新', (tester) async {
    final original = await mount(tester);
    var synchronouslyResolved = false;
    unawaited(
      original.obtainKey(ImageConfiguration.empty).then((_) {
        synchronouslyResolved = true;
      }),
    );
    expect(synchronouslyResolved, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 3),
          child: Center(
            child: VideoCover(
              url: 'http://127.0.0.1:${server.port}/square',
              size: 40,
              decodeAtDisplaySize: true,
            ),
          ),
        ),
      ),
    );
    expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
    expect(requestCounts['/square'], 1);
    final next = await mount(tester, path: '/landscape');
    expect(next, isNot(original));
    final nextImage = tester.widget<RawImage>(find.byType(RawImage)).image!;
    expect(nextImage.width, 240);
    expect(nextImage.height, 120);
    expect(requestCounts['/landscape'], 1);
  }, variant: platforms);

  _ImageHttpOverrides redirectImages() {
    final overrides = _ImageHttpOverrides(server.port);
    HttpOverrides.global = overrides;
    addTearDown(() {
      HttpOverrides.global = null;
      overrides.close();
    });
    return overrides;
  }

  testWidgets('网易歌曲封面在缩略预览中自动使用单UA兼容请求', (tester) async {
    final overrides = redirectImages();
    final provider = await mount(
      tester,
      url: 'http://p2.music.126.net/square?param=300y300',
    );
    expect(
      overrides.requests.single,
      Uri.parse('https://p2.music.126.net/square?param=300y300'),
    );
    expect(requestHeaders.single.userAgents, hasLength(1));
    expect(requestHeaders.single.userAgents.single, contains('Chrome/'));
    expect(requestHeaders.single.userAgents.single, isNot(contains('Dart/')));
    expect(requestHeaders.single.referer, 'https://music.163.com/');
    expect(tester.widget<RawImage>(find.byType(RawImage)).image!.width, 120);
    var synchronouslyResolved = false;
    unawaited(
      provider.obtainKey(ImageConfiguration.empty).then((_) {
        synchronouslyResolved = true;
      }),
    );
    expect(synchronouslyResolved, isTrue);
  }, variant: platforms);

  testWidgets('网易封面旧默认与显式兼容选项分别保留', (tester) async {
    final overrides = redirectImages();
    final original = await mount(
      tester,
      url: 'http://p1.music.126.net/square',
      decode: false,
    );
    expect(original is NetworkImage, !preview);
    expect(overrides.requests.single.scheme, preview ? 'https' : 'http');
    expect(
      requestHeaders.single.referer,
      preview ? 'https://music.163.com/' : isNull,
    );
    await mount(
      tester,
      url: 'http://p3.music.126.net/landscape',
      decode: false,
      netease: true,
    );
    expect(overrides.requests.last.scheme, 'https');
    expect(requestHeaders.last.userAgents, hasLength(1));
    expect(requestHeaders.last.userAgents.single, contains('Chrome/'));
    expect(
      tester.widget<RawImage>(find.byType(RawImage)).image!.width,
      preview ? 240 : 2048,
    );
  });

  testWidgets('不匹配网易域名继续原图片请求且不附加网易来源头', (tester) async {
    final overrides = redirectImages();
    for (final host in ['image.example.com', 'p1.music.126.net.example.com']) {
      await mount(tester, url: 'http://$host/square');
      expect(overrides.requests.last.scheme, 'http');
      expect(overrides.requests.last.host, host);
      expect(requestHeaders.last.referer, isNull);
      expect(requestHeaders.last.userAgents.single, contains('Dart/'));
      expect(tester.widget<RawImage>(find.byType(RawImage)).image!.width, 120);
    }
  });

  testWidgets('网易图片失败淘汰缓存后同URL可以重新加载', (tester) async {
    redirectImages();
    const url = 'http://p4.music.126.net/netease-retry';
    final provider = await mount(tester, url: url);
    expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
    final key = await provider.obtainKey(ImageConfiguration.empty);
    expect(PaintingBinding.instance.imageCache.containsKey(key), isFalse);
    images['/netease-retry'] = images['/square']!;
    try {
      await tester.pumpWidget(const SizedBox.shrink());
      await mount(tester, url: url);
      expect(tester.widget<RawImage>(find.byType(RawImage)).image!.width, 120);
      expect(requestCounts['/netease-retry'], 2);
      expect(tester.takeException(), isNull);
    } finally {
      images.remove('/netease-retry');
    }
  });

  test('网易图片地址只规范允许的host和协议', () {
    for (final value in [
      'http://p1.music.126.net/a.jpg?param=300y300',
      'https://p2.music.126.net/a.jpg?param=300y300',
      '//p3.music.126.net/a.jpg?param=300y300',
      'http://p4.music.126.net:80/a.jpg?param=300y300',
    ]) {
      final uri = neteaseCoverUri(value)!;
      expect(uri.scheme, 'https');
      expect(uri.port, 443);
      expect(uri.path, '/a.jpg');
      expect(uri.query, 'param=300y300');
    }
    for (final value in [
      null,
      '',
      'https://example.com/a.jpg',
      'https://p1.music.126.net.example.com/a.jpg',
      'https://user@p1.music.126.net/a.jpg',
      'https://p1.music.126.net:8443/a.jpg',
      'ftp://p1.music.126.net/a.jpg',
    ]) {
      expect(neteaseCoverUri(value), isNull, reason: '$value');
    }
  });

  for (final entry in [('/landscape', 240, 120), ('/portrait', 120, 240)]) {
    testWidgets('非方形${entry.$1}封面解码保持长宽比', (tester) async {
      await mount(tester, path: entry.$1);
      final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
      expect(image.width, entry.$2);
      expect(image.height, entry.$3);
      expect(tester.widget<Image>(find.byType(Image)).fit, BoxFit.cover);
    });
  }

  testWidgets('小封面不因解码目标大而放大', (tester) async {
    await mount(tester, path: '/small');
    final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
    expect(image.width, 32);
    expect(image.height, 16);
  });

  testWidgets('同地址详情封面有独立解码尺寸且不会复用缩略图', (tester) async {
    final small = await mount(tester);
    final thumbnailWidth = tester
        .widget<RawImage>(find.byType(RawImage))
        .image!
        .width;
    final large = await mount(tester, size: 320);
    final detail = tester.widget<RawImage>(find.byType(RawImage)).image!;
    expect(thumbnailWidth, 120);
    expect(detail.width, 960);
    expect(
      await small.obtainKey(ImageConfiguration.empty),
      isNot(await large.obtainKey(ImageConfiguration.empty)),
    );
  });

  testWidgets('坏图保留音乐占位图与原布局', (tester) async {
    final provider = await mount(tester, path: '/missing');
    expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
    expect(tester.getSize(find.byType(VideoCover)), const Size(40, 40));
    expect(tester.takeException(), isNull);
    final key = await provider.obtainKey(ImageConfiguration.empty);
    expect(PaintingBinding.instance.imageCache.containsKey(key), isFalse);
    images['/missing'] = images['/square']!;
    try {
      await tester.pumpWidget(const SizedBox.shrink());
      await mount(tester, path: '/missing');
      final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
      expect(image.width, 120);
      expect(image.height, 120);
    } finally {
      images.remove('/missing');
    }
  });

  testWidgets('空封面沿用原占位图', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Center(child: VideoCover(size: 40, decodeAtDisplaySize: true)),
      ),
    );
    expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(tester.getSize(find.byType(VideoCover)), const Size(40, 40));
  });
}
