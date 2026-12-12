import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// 调用电脑端遥控器（StableConnect.Remote）接口时出现的、可以直接给用户看的错误
class ApiException implements Exception {
  ApiException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 电脑端遥控器的 HTTP 接口客户端。所有请求都带 X-Token 令牌头。
class RemoteApi {
  RemoteApi({required this.host, required this.port, required this.token});

  final String host;
  final int port;
  final String token;

  static final http.Client _client = http.Client();

  Uri _uri(List<String> segments, [Map<String, String>? query]) => Uri(
        scheme: 'http',
        host: host,
        port: port,
        pathSegments: ['api', ...segments],
        queryParameters: query,
      );

  Map<String, String> get _headers => {'X-Token': token};

  Future<http.Response> _send(Future<http.Response> Function() request,
      {Duration timeout = const Duration(seconds: 15)}) async {
    final http.Response res;
    try {
      res = await request().timeout(timeout);
    } on Exception {
      throw ApiException('连不上电脑，请确认 Tailscale 已连接、电脑端遥控器正在运行');
    }
    if (res.statusCode == 401) {
      throw ApiException('令牌错误，请在设置里重新填写');
    }
    if (res.statusCode >= 400) {
      var message = '出错了（${res.statusCode}）';
      try {
        message = (jsonDecode(utf8.decode(res.bodyBytes))['error'] as String?) ?? message;
      } catch (_) {}
      throw ApiException(message);
    }
    return res;
  }

  dynamic _decode(http.Response res) => jsonDecode(utf8.decode(res.bodyBytes));

  Future<String> _postAction(List<String> segments, [Map<String, String>? query]) async {
    final res = await _send(() => _client.post(_uri(segments, query), headers: _headers));
    return (_decode(res)['message'] as String?) ?? '好';
  }

  Future<PcStatus> status() async {
    final res = await _send(() => _client.get(_uri(['status']), headers: _headers),
        timeout: const Duration(seconds: 6));
    return PcStatus.fromJson(_decode(res) as Map<String, dynamic>);
  }

  Future<String> lock() => _postAction(['lock']);
  Future<String> monitorOff() => _postAction(['monitor-off']);
  Future<String> sleep() => _postAction(['sleep']);
  Future<String> shutdown({int delaySeconds = 60}) =>
      _postAction(['shutdown'], {'delay': '$delaySeconds'});
  Future<String> cancelShutdown() => _postAction(['shutdown', 'cancel']);

  /// name: up / down / mute / playpause / next / prev
  Future<String> key(String name, {int times = 1}) =>
      _postAction(['key', name], {'times': '$times'});

  Future<String> getClipboard() async {
    final res = await _send(() => _client.get(_uri(['clipboard']), headers: _headers));
    return utf8.decode(res.bodyBytes);
  }

  Future<String> setClipboard(String text) async {
    final res = await _send(() => _client.post(
          _uri(['clipboard']),
          headers: {..._headers, 'Content-Type': 'application/json'},
          body: jsonEncode({'text': text}),
        ));
    return (_decode(res)['message'] as String?) ?? '好';
  }

  Future<Uint8List> screenshot({double scale = 0.5, int quality = 70}) async {
    final res = await _send(
      () => _client.get(_uri(['screenshot'], {'scale': '$scale', 'quality': '$quality'}),
          headers: _headers),
      timeout: const Duration(seconds: 30),
    );
    return res.bodyBytes;
  }

  Future<List<String>> apps() async {
    final res = await _send(() => _client.get(_uri(['apps']), headers: _headers));
    return (_decode(res) as List).cast<String>();
  }

  Future<String> launchApp(String name) => _postAction(['apps', name]);

  /// 实时画面：把手机生成的 WebRTC offer 发给电脑，返回电脑的 answer（SDP 文本）。
  /// virtualSize 不为空时看虚拟屏幕（电脑把它调成这个分辨率），否则看电脑主屏。
  Future<String> streamOffer(String sdp, {int fps = 60, int mbps = 12, (int, int)? virtualSize}) async {
    final query = {'fps': '$fps', 'mbps': '$mbps'};
    if (virtualSize != null) {
      query.addAll({'virtual': '1', 'w': '${virtualSize.$1}', 'h': '${virtualSize.$2}'});
    }
    final res = await _send(
      () => _client.post(
        _uri(['stream', 'offer'], query),
        headers: {..._headers, 'Content-Type': 'application/json'},
        body: jsonEncode({'sdp': sdp}),
      ),
      timeout: const Duration(seconds: 20),
    );
    return _decode(res)['sdp'] as String;
  }

  Future<void> streamStop() => _postAction(['stream', 'stop']);

  /// 电脑上装没装虚拟屏幕驱动
  Future<bool> virtualDisplayAvailable() async {
    final res = await _send(() => _client.get(_uri(['stream', 'info']), headers: _headers),
        timeout: const Duration(seconds: 6));
    return (_decode(res) as Map<String, dynamic>)['virtualDisplay'] == true;
  }
}

class PcStatus {
  PcStatus({
    required this.host,
    required this.time,
    required this.uptime,
    required this.cpuPercent,
    required this.memoryPercent,
    required this.memoryTotalGB,
  });

  factory PcStatus.fromJson(Map<String, dynamic> j) => PcStatus(
        host: j['host'] as String? ?? '',
        time: j['time'] as String? ?? '',
        uptime: j['uptime'] as String? ?? '',
        cpuPercent: (j['cpuPercent'] as num?)?.toDouble() ?? 0,
        memoryPercent: (j['memoryPercent'] as num?)?.toInt() ?? 0,
        memoryTotalGB: (j['memoryTotalGB'] as num?)?.toDouble() ?? 0,
      );

  final String host;
  final String time;
  final String uptime;
  final double cpuPercent;
  final int memoryPercent;
  final double memoryTotalGB;
}
