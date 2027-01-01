import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'app_mode.dart';
import 'update.dart';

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

  Uri _uri(List<String> segments, [Map<String, String>? query]) =>
      Uri(scheme: 'http', host: host, port: port, pathSegments: ['api', ...segments], queryParameters: query);

  Map<String, String> get _headers => {'X-Token': token};

  /// 图片、视频直接从网址读（预览）时要带的请求头
  Map<String, String> get authHeaders => _headers;

  Future<http.Response> _send(
    Future<http.Response> Function() request, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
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
    final res = await _send(
      () => _client.get(_uri(['status']), headers: _headers),
      timeout: const Duration(seconds: 6),
    );
    return PcStatus.fromJson(_decode(res) as Map<String, dynamic>);
  }

  Future<String> lock() => _postAction(['lock']);
  Future<String> monitorOff() => _postAction(['monitor-off']);
  Future<String> sleep() => _postAction(['sleep']);
  Future<String> shutdown({int delaySeconds = 5}) => _postAction(['shutdown'], {'delay': '$delaySeconds'});
  Future<String> cancelShutdown() => _postAction(['shutdown', 'cancel']);
  Future<String> restart({int delaySeconds = 5}) => _postAction(['restart'], {'delay': '$delaySeconds'});
  Future<String> logoff() => _postAction(['logoff']);

  /// name: up / down / mute / playpause / next / prev
  Future<String> key(String name, {int times = 1}) => _postAction(['key', name], {'times': '$times'});

  /// 电脑上按一下一组键（比如 ['ctrl', 'shift', 'esc']）。实时画面没有画面连接时用（界面编辑器里）
  Future<void> combo(List<String> keys) => _postAction(['combo'], {'k': keys.join(',')});

  /// 电脑主音量（0~100）和是否静音
  Future<({int level, bool muted})> volume() async {
    final res = await _send(
      () => _client.get(_uri(['volume']), headers: _headers),
      timeout: const Duration(seconds: 6),
    );
    return _volume(_decode(res));
  }

  /// 设电脑主音量（调大会顺便取消静音），返回设好后的样子
  Future<({int level, bool muted})> setVolume(int level) async {
    final res = await _send(
      () => _client.put(_uri(['volume'], {'level': '${level.clamp(0, 100)}'}), headers: _headers),
      timeout: const Duration(seconds: 6),
    );
    return _volume(_decode(res));
  }

  static ({int level, bool muted}) _volume(dynamic j) =>
      (level: ((j['level'] as num?) ?? 0).round(), muted: j['muted'] == true);

  Future<String> getClipboard() async {
    final res = await _send(() => _client.get(_uri(['clipboard']), headers: _headers));
    return utf8.decode(res.bodyBytes);
  }

  Future<String> setClipboard(String text) async {
    final res = await _send(
      () => _client.post(
        _uri(['clipboard']),
        headers: {..._headers, 'Content-Type': 'application/json'},
        body: jsonEncode({'text': text}),
      ),
    );
    return (_decode(res)['message'] as String?) ?? '好';
  }

  /// 界面编辑器把电脑剪贴板里的文字发到手机（手机开着 App 时自动放进手机剪贴板）
  Future<String> sendClipToPhone(String text) async {
    final res = await _send(
      () => _client.post(
        _uri(['clipboard', 'phone']),
        headers: {..._headers, 'Content-Type': 'application/json'},
        body: jsonEncode({'text': text}),
      ),
    );
    return (_decode(res)['message'] as String?) ?? '好';
  }

  /// 等手机来取的剪贴板文字。没有 = null
  Future<({String id, String text})?> phoneClip() async {
    final res = await _send(() => _client.get(_uri(['clipboard', 'phone']), headers: _headers));
    if (res.statusCode == 204 || res.bodyBytes.isEmpty) return null;
    final j = _decode(res) as Map<String, dynamic>;
    return (id: j['id'] as String? ?? '', text: j['text'] as String? ?? '');
  }

  /// 收到了（或者不发了）
  Future<void> removePhoneClip(String id) =>
      _send(() => _client.delete(_uri(['clipboard', 'phone', id]), headers: _headers));

  Future<Uint8List> screenshot({double scale = 0.5, int quality = 70}) async {
    final res = await _send(
      () => _client.get(_uri(['screenshot'], {'scale': '$scale', 'quality': '$quality'}), headers: _headers),
      timeout: const Duration(seconds: 30),
    );
    return res.bodyBytes;
  }

  Future<List<String>> apps() async {
    final res = await _send(() => _client.get(_uri(['apps']), headers: _headers));
    return (_decode(res) as List).cast<String>();
  }

  Future<String> launchApp(String name) => _postAction(['apps', name]);

  /// 电脑上装的程序（开始菜单里的快捷方式），"添加程序"时从这里挑
  Future<List<InstalledApp>> installedApps() async {
    final res = await _send(() => _client.get(_uri(['apps', 'installed']), headers: _headers));
    final list = (_decode(res) as Map<String, dynamic>)['apps'] as List;
    return [
      for (final a in list.cast<Map<String, dynamic>>())
        InstalledApp(a['name'] as String? ?? '', a['path'] as String? ?? ''),
    ];
  }

  /// 加一个（或改一个）能从手机打开的程序。command = .exe / .lnk 的完整路径
  Future<String> saveApp(String name, String command) async {
    final res = await _send(
      () => _client.put(
        _uri(['apps', name]),
        headers: {..._headers, 'Content-Type': 'application/json'},
        body: jsonEncode({'command': command}),
      ),
    );
    return (_decode(res)['message'] as String?) ?? '好';
  }

  /// 删掉一个程序（包括默认的记事本、计算器）
  Future<String> deleteApp(String name) async {
    final res = await _send(() => _client.delete(_uri(['apps', name]), headers: _headers));
    return (_decode(res)['message'] as String?) ?? '好';
  }

  /// 电脑上现在开着的程序窗口（按程序归在一起，从最前到最后）
  Future<List<PcWindow>> windows() async {
    final res = await _send(() => _client.get(_uri(['windows']), headers: _headers));
    final list = (_decode(res) as Map<String, dynamic>)['windows'] as List;
    return [for (final w in list) PcWindow.fromJson(w as Map<String, dynamic>)];
  }

  /// 主页布局（JSON）。电脑上还没保存过 = null
  Future<Object?> layout() async {
    final res = await _send(
      () => _client.get(_uri(['layout']), headers: _headers),
      timeout: const Duration(seconds: 6),
    );
    if (res.statusCode == 204 || res.bodyBytes.isEmpty) return null;
    return _decode(res);
  }

  /// 存在电脑上的一组设置（比如 'live' = 实时画面设置）。没存过 = null。
  /// iPhone、iPad、电脑（界面编辑器）各存各的（带上 dev=这台设备是哪种），互不同步
  Future<Map<String, dynamic>?> prefs(String name) async {
    final res = await _send(
      () => _client.get(_uri(['prefs', name], {'dev': AppMode.device}), headers: _headers),
      timeout: const Duration(seconds: 4),
    );
    if (res.statusCode == 204 || res.bodyBytes.isEmpty) return null;
    return _decode(res) as Map<String, dynamic>;
  }

  Future<String> savePrefs(String name, Map<String, dynamic> value) async {
    final res = await _send(
      () => _client.put(
        _uri(['prefs', name], {'dev': AppMode.device}),
        headers: {..._headers, 'Content-Type': 'application/json'},
        body: jsonEncode(value),
      ),
    );
    return (_decode(res)['message'] as String?) ?? '好';
  }

  /// 电脑上备好的最新手机 App 安装包
  Future<UpdateInfo> update() async {
    final res = await _send(
      () => _client.get(_uri(['update']), headers: _headers),
      timeout: const Duration(seconds: 6),
    );
    return UpdateInfo.fromJson(_decode(res) as Map<String, dynamic>);
  }

  /// 保存主页布局；layout 为 null = 恢复默认（删掉电脑上保存的）
  Future<String> saveLayout(Map<String, dynamic>? layout) async {
    final res = layout == null
        ? await _send(() => _client.delete(_uri(['layout']), headers: _headers))
        : await _send(
            () => _client.put(
              _uri(['layout']),
              headers: {..._headers, 'Content-Type': 'application/json'},
              body: jsonEncode(layout),
            ),
          );
    return (_decode(res)['message'] as String?) ?? '好';
  }

  /// 实时画面：把手机生成的 WebRTC offer 发给电脑，返回电脑的 answer（SDP 文本）。
  /// virtualSize 不为空时看虚拟屏幕（电脑把它调成这个分辨率），否则看电脑主屏。
  /// mainSize：看主屏时临时换成的分辨率（null = 保持原样）。
  /// scale：Windows 缩放百分比（虚拟屏幕 0 = 自动；主屏 0 = 保持原样）。
  /// solo：看虚拟屏幕时把电脑上的窗口都挪过去（显示器都不动）。
  /// cursor：画面里画不画电脑的鼠标指针（用模拟指针时不画）。
  /// remember：按线路记住画质（电脑从这条线路上次稳定的那一档开始）。
  /// codec：'h264' 或 'h265'（手机不支持 H.265 时电脑自动用 H.264）。
  /// fastRecover：每 1 秒一个完整画面（默认 2 秒），丢包后恢复更快。
  /// primary：看虚拟屏幕时把它设成电脑的主屏（看完恢复）。
  /// adapt：网差时自动降低清晰度（false = 一直按选的码率发）。
  /// autoTop：画质"自动"——电脑看线路封顶：在家按 mbps，不在家最高 6 Mbps。
  /// fec：纠错包多发百分之几的流量（0 = 不发，-1 = 自动）。
  /// muteAll：看的时候电脑自己一直不出声。pauseBg：进来时暂停电脑上在放的音乐。
  Future<String> streamOffer(
    String sdp, {
    int fps = 60,
    bool fixedFps = false,
    bool autoTop = false,
    int mbps = 12,
    (int, int)? virtualSize,
    (int, int)? mainSize,
    int scale = 0,
    bool solo = false,
    bool cursor = true,
    bool remember = true,
    bool adapt = true,
    bool primary = true,
    String codec = 'h264',
    bool fastRecover = false,
    int fec = 0,
    int audio = 0,
    bool muteAll = false,
    bool pauseBg = false,
  }) async {
    final query = {'fps': '$fps', 'mbps': '$mbps'};
    // 固定帧数：网慢自动降画质时只降码率，不降帧数（不带 = 帧数跟着码率降）
    if (fixedFps) query['fpsfix'] = '1';
    if (autoTop) query['qauto'] = '1';
    if (virtualSize != null) {
      query.addAll({'virtual': '1', 'w': '${virtualSize.$1}', 'h': '${virtualSize.$2}'});
    } else if (mainSize != null) {
      query.addAll({'w': '${mainSize.$1}', 'h': '${mainSize.$2}'});
    }
    if (scale > 0) query['scale'] = '$scale';
    if (solo && virtualSize != null) query['solo'] = '1';
    if (!cursor) query['cursor'] = '0';
    if (!remember) query['remember'] = '0';
    if (!adapt) query['adapt'] = '0';
    // 明确说要不要设成主屏（电脑端不带这个参数 = 不设，照顾还不知道这个设置的老版本 App）
    if (virtualSize != null) query['primary'] = primary ? '1' : '0';
    if (codec == 'h265') query['codec'] = 'h265';
    if (fastRecover) query['kf'] = '1';
    if (fec != 0) query['fec'] = fec < 0 ? 'auto' : '$fec';
    // 带声音通道：1 = 电脑的声音马上放，2 = 先不放（喇叭关着）。之后用数据通道开关，麦克风也走这里
    if (audio > 0) query['audio'] = '$audio';
    if (muteAll) query['muteall'] = '1';
    if (pauseBg) query['pausebg'] = '1';
    // 这台设备是哪种：电脑按它读这台设备自己的设置（比如窗口顺序）
    query['dev'] = AppMode.device;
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

  /// 视频卡住时的备用：电脑上正在看的那块屏幕的一张截图（JPEG，长边不超过 max）。
  /// 没在看实时画面时返回 null
  Future<Uint8List?> streamSnapshot({int max = 1280, int quality = 55}) async {
    final res = await _client
        .get(_uri(['stream', 'snapshot'], {'max': '$max', 'quality': '$quality'}), headers: _headers)
        .timeout(const Duration(seconds: 6));
    if (res.statusCode != 200 || res.bodyBytes.isEmpty) return null;
    return res.bodyBytes;
  }

  /// 刚点进实时画面：让电脑先把虚拟屏幕开好（和建连接同时做，画面早出来几秒）。不等结果
  Future<void> streamWarm(int w, int h) => _postAction(['stream', 'warm'], {'w': '$w', 'h': '$h'});

  /// 看实时画面时一直连着电脑（几乎不传东西）。App 被划掉时手机系统会马上断开它，
  /// 电脑据此马上放回窗口、关虚拟屏幕，不用等心跳超时。abort 完成 = 自己断开。
  /// 连接结束时返回电脑的回应码（404 = 电脑端是老版本，没有这个功能）
  Future<int> streamAlive(Future<void> abort) async {
    final req = http.AbortableRequest('GET', _uri(['stream', 'alive']), abortTrigger: abort)..headers.addAll(_headers);
    final res = await _client.send(req);
    await res.stream.drain<void>();
    return res.statusCode;
  }

  /// now = 马上把窗口放回原处、关掉虚拟屏幕（退出实时画面时）；不填 = 过几秒再收拾（方便马上重连）
  Future<void> streamStop({bool now = false}) => _postAction(['stream', 'stop'], now ? {'now': '1'} : null);

  // ── 照片和文件 ────────────────────────────────────────────────────────

  /// 把一个文件传到电脑（存进"手机传来的"文件夹）。
  /// onProgress(已传, 总共)；cancel 完成 = 取消。返回电脑上存成的文件名和所在文件夹
  Future<({String name, String folder})> uploadFile(
    File file, {
    required String name,
    void Function(int sent, int total)? onProgress,
    Future<void>? cancel,
  }) async {
    final total = await file.length();
    final req = http.AbortableStreamedRequest('POST', _uri(['files', 'inbox'], {'name': name}), abortTrigger: cancel)
      ..headers.addAll(_headers)
      ..headers['Content-Type'] = 'application/octet-stream'
      ..contentLength = total;
    var sent = 0;
    // addStream 会等网络发出去再读下一块，大视频也不会整个读进内存
    final feeding = req.sink
        .addStream(
          file.openRead().map((chunk) {
            sent += chunk.length;
            onProgress?.call(sent, total);
            return chunk;
          }),
        )
        .then((_) => req.sink.close(), onError: (Object _) => req.sink.close());
    final res = await _sendStreamed(req);
    await feeding;
    final j = _decode(res) as Map<String, dynamic>;
    return (name: (j['name'] as String?) ?? name, folder: (j['folder'] as String?) ?? '');
  }

  /// 手机传来的存在电脑哪个文件夹
  Future<PhoneFolders> folders() async {
    final res = await _send(() => _client.get(_uri(['files', 'folders']), headers: _headers));
    return PhoneFolders.fromJson(_decode(res) as Map<String, dynamic>);
  }

  /// 改"手机传来的"文件夹（'' = 恢复默认）。返回改好后的位置
  Future<String> setInboxFolder(String folder) async {
    final res = await _send(
      () => _client.put(
        _uri(['files', 'folders']),
        headers: {..._headers, 'Content-Type': 'application/json'},
        body: jsonEncode({'inbox': folder}),
      ),
    );
    return (_decode(res) as Map<String, dynamic>)['inbox'] as String? ?? '';
  }

  /// 界面编辑器把电脑上的文件放进"发到手机"列表（不复制，只记下位置；只有本机能加）
  Future<String> addToOutbox(List<String> paths) async {
    final res = await _send(
      () => _client.post(
        _uri(['files', 'outbox', 'add']),
        headers: {..._headers, 'Content-Type': 'application/json'},
        body: jsonEncode({'paths': paths}),
      ),
    );
    return (_decode(res)['message'] as String?) ?? '好';
  }

  /// 等手机来取的文件
  Future<List<RemoteFile>> outbox() async {
    final res = await _send(() => _client.get(_uri(['files', 'outbox']), headers: _headers));
    return [
      for (final f in ((_decode(res) as Map<String, dynamic>)['files'] as List? ?? []))
        if (f is Map<String, dynamic>) RemoteFile.fromJson(f),
    ];
  }

  /// 文件本身的网址（视频预览直接播）
  Uri fileUri(RemoteFile f) => _uri(['files', 'outbox', f.id]);

  /// 预览图网址（JPEG，最长边 size 像素）
  Uri thumbnailUri(RemoteFile f, int size) => _uri(['files', 'outbox', f.id, 'thumb'], {'size': '$size'});

  /// 把"发到手机"里的一个文件下载到 target
  Future<void> downloadFile(
    RemoteFile file,
    File target, {
    void Function(int received, int total)? onProgress,
    Future<void>? cancel,
  }) async {
    final req = http.AbortableRequest('GET', fileUri(file), abortTrigger: cancel)..headers.addAll(_headers);
    final http.StreamedResponse res;
    try {
      res = await _client.send(req).timeout(const Duration(seconds: 20));
    } on http.RequestAbortedException {
      throw ApiException('已取消');
    } on Exception {
      throw ApiException('连不上电脑，请确认 Tailscale 已连接、电脑端遥控器正在运行');
    }
    if (res.statusCode >= 400) _throwFor(res.statusCode, await res.stream.toBytes());
    final total = res.contentLength ?? 0;
    var received = 0;
    final out = target.openWrite();
    try {
      await for (final chunk in res.stream) {
        out.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
    } on http.RequestAbortedException {
      throw ApiException('已取消');
    } on Exception {
      throw ApiException('没收完，连接断了');
    } finally {
      await out.close();
    }
    if (total > 0 && received != total) throw ApiException('没收完，连接断了');
  }

  /// 从"发到手机"列表里去掉（电脑上的原文件不删）
  Future<String> removeFromOutbox(RemoteFile f) async {
    final res = await _send(() => _client.delete(_uri(['files', 'outbox', f.id]), headers: _headers));
    return (_decode(res)['message'] as String?) ?? '好';
  }

  /// 清空"发到手机"列表
  Future<String> clearOutbox() async {
    final res = await _send(() => _client.delete(_uri(['files', 'outbox']), headers: _headers));
    return (_decode(res)['message'] as String?) ?? '好';
  }

  /// 在电脑上打开"手机传来的"文件夹
  Future<String> openInboxFolder() => _postAction(['files', 'open']);

  Future<http.Response> _sendStreamed(http.BaseRequest req) async {
    final http.Response res;
    try {
      res = await http.Response.fromStream(await _client.send(req));
    } on http.RequestAbortedException {
      throw ApiException('已取消');
    } on Exception {
      throw ApiException('没传完，连接断了。请确认 Tailscale 已连接、电脑端遥控器正在运行');
    }
    if (res.statusCode >= 400) _throwFor(res.statusCode, res.bodyBytes);
    return res;
  }

  Never _throwFor(int status, List<int> body) {
    if (status == 401) throw ApiException('令牌错误，请在设置里重新填写');
    var message = '出错了（$status）';
    try {
      message = (jsonDecode(utf8.decode(body))['error'] as String?) ?? message;
    } catch (_) {}
    throw ApiException(message);
  }

  /// 看屏幕前先问电脑：虚拟屏幕驱动装没装、主屏能选哪些分辨率和缩放
  Future<StreamInfo> streamInfo() async {
    final res = await _send(
      () => _client.get(_uri(['stream', 'info']), headers: _headers),
      timeout: const Duration(seconds: 6),
    );
    return StreamInfo.fromJson(_decode(res) as Map<String, dynamic>);
  }
}

/// 手机传来的照片存在电脑哪个文件夹
class PhoneFolders {
  const PhoneFolders({required this.inbox, this.inboxDefault = ''});
  final String inbox, inboxDefault;

  factory PhoneFolders.fromJson(Map<String, dynamic> j) =>
      PhoneFolders(inbox: j['inbox'] as String? ?? '', inboxDefault: j['inboxDefault'] as String? ?? '');
}

/// 电脑上等手机来取的一个文件
class RemoteFile {
  const RemoteFile({
    required this.id,
    required this.name,
    required this.size,
    required this.time,
    required this.kind,
    this.path,
  });

  /// 电脑给的编号（网址里用它，不用路径）
  final String id;
  final String name;
  final int size;
  final DateTime time;

  /// image / video / other
  final String kind;

  /// 电脑上的完整路径（只有本机的界面编辑器拿得到）
  final String? path;

  bool get isImage => kind == 'image';
  bool get isVideo => kind == 'video';
  bool get isMedia => isImage || isVideo;

  factory RemoteFile.fromJson(Map<String, dynamic> j) => RemoteFile(
    id: j['id'] as String? ?? j['name'] as String? ?? '',
    name: j['name'] as String? ?? '',
    size: (j['size'] as num?)?.toInt() ?? 0,
    time: DateTime.fromMillisecondsSinceEpoch((j['time'] as num?)?.toInt() ?? 0),
    kind: j['kind'] as String? ?? 'other',
    path: j['path'] as String?,
  );

  @override
  bool operator ==(Object other) => other is RemoteFile && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// 1.5 MB 这样的大小
String formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  if (bytes < 1024 * 1024 * 1024) return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}

/// 电脑端 /api/stream/info 的内容
class StreamInfo {
  const StreamInfo({required this.virtualDisplay, this.virtualScales = const [], this.main});

  final bool virtualDisplay;

  /// 虚拟屏幕可以选的缩放（真正能用的档位要等屏幕开好后电脑再告诉我们）
  final List<int> virtualScales;

  /// 主屏信息（老版本电脑端没有）
  final MainScreenInfo? main;

  factory StreamInfo.fromJson(Map<String, dynamic> j) => StreamInfo(
    virtualDisplay: j['virtualDisplay'] == true,
    virtualScales: _ints(j['virtualScales']),
    main: j['main'] is Map<String, dynamic> ? MainScreenInfo.fromJson(j['main'] as Map<String, dynamic>) : null,
  );
}

class MainScreenInfo {
  const MainScreenInfo({
    required this.width,
    required this.height,
    required this.scale,
    required this.scales,
    required this.modes,
    required this.originalWidth,
    required this.originalHeight,
    required this.originalScale,
  });

  /// 现在的分辨率和缩放
  final int width, height, scale;

  /// 能选的缩放、分辨率（大的在前）
  final List<int> scales;
  final List<(int, int)> modes;

  /// 没被遥控器改过之前的样子
  final int originalWidth, originalHeight, originalScale;

  factory MainScreenInfo.fromJson(Map<String, dynamic> j) => MainScreenInfo(
    width: (j['width'] as num?)?.toInt() ?? 0,
    height: (j['height'] as num?)?.toInt() ?? 0,
    scale: (j['scale'] as num?)?.toInt() ?? 0,
    scales: _ints(j['scales']),
    modes: [
      for (final m in (j['modes'] as List? ?? []))
        if (m is List && m.length == 2) ((m[0] as num).toInt(), (m[1] as num).toInt()),
    ],
    originalWidth: (j['originalWidth'] as num?)?.toInt() ?? 0,
    originalHeight: (j['originalHeight'] as num?)?.toInt() ?? 0,
    originalScale: (j['originalScale'] as num?)?.toInt() ?? 0,
  );
}

List<int> _ints(Object? v) => [for (final x in (v as List? ?? [])) (x as num).toInt()];

class PcStatus {
  PcStatus({
    required this.host,
    required this.time,
    required this.uptime,
    required this.cpuPercent,
    required this.memoryPercent,
    required this.memoryTotalGB,
    this.clip,
  });

  factory PcStatus.fromJson(Map<String, dynamic> j) => PcStatus(
    host: j['host'] as String? ?? '',
    time: j['time'] as String? ?? '',
    uptime: j['uptime'] as String? ?? '',
    cpuPercent: (j['cpuPercent'] as num?)?.toDouble() ?? 0,
    memoryPercent: (j['memoryPercent'] as num?)?.toInt() ?? 0,
    memoryTotalGB: (j['memoryTotalGB'] as num?)?.toDouble() ?? 0,
    clip: j['clip'] as String?,
  );

  final String host;
  final String time;
  final String uptime;
  final double cpuPercent;
  final int memoryPercent;
  final double memoryTotalGB;

  /// 电脑发来的剪贴板等着收 = 它的编号
  final String? clip;
}

/// 电脑上开着的一个程序（可能有几个窗口）
class PcWindow {
  const PcWindow({
    required this.app,
    required this.name,
    required this.title,
    required this.count,
    this.tabs = const [],
  });

  factory PcWindow.fromJson(Map<String, dynamic> m) => PcWindow(
    app: m['app'] as String? ?? '',
    name: m['name'] as String? ?? '',
    title: m['title'] as String? ?? '',
    count: m['count'] as int? ?? 1,
    tabs: [for (final t in (m['tabs'] as List? ?? const [])) ?(t is String ? t : null)],
  );

  /// 保存顺序时用的名字：普通程序 = 程序名（不带 .exe）；浏览器每个窗口一条 = "chrome#网页标题"
  final String app;

  /// 好看的名字（比如"Google Chrome"）
  final String name;

  /// 最前面那个窗口的标题
  final String title;

  /// 有几个窗口
  final int count;

  /// 浏览器窗口里的标签页标题（别的程序是空的）
  final List<String> tabs;

  /// 浏览器的一个窗口（不是整个程序）
  bool get isBrowserWindow => app.contains('#');

  /// 程序名（"chrome#网页" → "chrome"）
  String get program => app.split('#').first;
}

/// 电脑上装的一个程序（开始菜单里的快捷方式）
class InstalledApp {
  const InstalledApp(this.name, this.path);

  final String name;
  final String path;
}
