// 视觉能力探测测试：用本地 HTTP 服务模拟 OpenAI 兼容接口的各类响应

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:zhidu/models/app_settings.dart';
import 'package:zhidu/services/ai_service.dart';

/// 启动本地模拟服务并返回它对应的 AI 配置
Future<(HttpServer, AiSettings)> _startServer(
  Future<void> Function(HttpRequest request) handler,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen(handler);
  final settings = AiSettings(
    apiKey: 'test-key',
    model: 'test-model',
    baseUrl: 'http://127.0.0.1:${server.port}',
  );
  return (server, settings);
}

/// 返回固定状态码与响应体的处理器
Future<void> Function(HttpRequest) _respond(int statusCode, String body) {
  return (HttpRequest request) async {
    await request.drain<void>();
    request.response.statusCode = statusCode;
    request.response.headers.contentType = ContentType.json;
    request.response.write(body);
    await request.response.close();
  };
}

void main() {
  final ai = AIService();

  test('模型读出固定文字判定支持看图', () async {
    final (server, settings) = await _startServer(_respond(
      200,
      '{"choices":[{"message":{"content":"ZX81"}}]}',
    ));
    addTearDown(() => server.close(force: true));

    expect(await ai.probeVisionSupport(settings), isTrue);
  });

  test('正常返回但答案不对判定不支持看图', () async {
    final (server, settings) = await _startServer(_respond(
      200,
      '{"choices":[{"message":{"content":"图片"}}]}',
    ));
    addTearDown(() => server.close(force: true));

    expect(await ai.probeVisionSupport(settings), isFalse);
  });

  test('接口明确拒绝图片内容判定不支持看图', () async {
    final (server, settings) = await _startServer(_respond(
      400,
      '{"error":{"message":"unknown variant `image_url`, expected `text`; image input is not supported"}}',
    ));
    addTearDown(() => server.close(force: true));

    expect(await ai.probeVisionSupport(settings), isFalse);
  });

  test('服务端异常无法判断时返回 null', () async {
    final (server, settings) =
        await _startServer(_respond(500, '{"error":"internal"}'));
    addTearDown(() => server.close(force: true));

    expect(await ai.probeVisionSupport(settings), isNull);
  });

  test('网络不可达时返回 null', () async {
    final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = probe.port;
    await probe.close(force: true);
    final settings = AiSettings(
      apiKey: 'test-key',
      model: 'test-model',
      baseUrl: 'http://127.0.0.1:$port',
    );

    expect(await ai.probeVisionSupport(settings), isNull);
  });

  test('配置无效时不发起探测，返回 null', () async {
    final settings = AiSettings(model: 'm');
    expect(await ai.probeVisionSupport(settings), isNull);
  });
}
