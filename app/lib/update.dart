import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import 'ui/neu.dart';

/// 这个 App 是第几版：GitHub 打包时填进来（--dart-define=SC_BUILD=第几次打包）。
/// 0 = 自己电脑上编译的开发版（界面编辑器也是），不提示更新。
const int appBuild = int.fromEnvironment('SC_BUILD');

/// 电脑上备好的最新安装包（遥控器自动从 GitHub 下载的）
class UpdateInfo {
  const UpdateInfo({
    required this.build,
    this.title = '',
    this.time,
    this.size = 0,
    this.url,
    this.source,
    this.problem,
  });

  /// 第几版；0 = 电脑上还没有
  final int build;

  /// 这一版改了什么（打包时的提交说明）
  final String title;
  final DateTime? time;
  final int size;

  /// 安装包的下载地址（App 自己下载，再交给 SideStore 安装）
  final String? url;

  /// AltStore "来源"的地址：在 AltStore 里添加后，新版会出现在它的更新里。null = 电脑上还没有
  final String? source;

  /// 电脑那边检查新版时遇到的问题（比如 GitHub 连不上）
  final String? problem;

  factory UpdateInfo.fromJson(Map<String, dynamic> m) => UpdateInfo(
    build: (m['build'] as num?)?.toInt() ?? 0,
    title: m['title'] as String? ?? '',
    time: DateTime.tryParse(m['time'] as String? ?? '')?.toLocal(),
    size: (m['size'] as num?)?.toInt() ?? 0,
    url: m['url'] as String?,
    source: m['source'] as String?,
    problem: m['problem'] as String?,
  );

  /// 要不要提示更新：只有 iPhone/iPad 上、从 GitHub 打包的正式版，电脑上的又比自己新，才提示
  bool isNewerThan(int current, {TargetPlatform? platform}) =>
      current > 0 && build > current && url != null && (platform ?? defaultTargetPlatform) == TargetPlatform.iOS;

  /// 让 AltStore 下载并安装这个安装包的链接（在家用：AltStore 自己从电脑下载）
  Uri get altStoreUri => Uri(scheme: 'altstore', host: 'install', queryParameters: {'url': url});

  /// 打开 AltStore 添加来源的链接
  Uri? get addSourceUri =>
      source == null ? null : Uri(scheme: 'altstore', host: 'source', queryParameters: {'url': source});

  /// 下载下来存成什么名字：用地址里的文件名，取不到就用"Reach-第几版.ipa"
  String get fileName {
    final last = Uri.tryParse(url ?? '')?.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? '';
    return last.toLowerCase().endsWith('.ipa') ? last : 'Reach-$build.ipa';
  }
}

/// 把安装包下载到 [dir] 里（先清掉里面以前下载的安装包），返回下载好的文件。
/// 为什么 App 自己下载、不像以前那样把网址交给 AltStore / SideStore：
/// 下载要走 Tailscale（只有它连得上电脑），SideStore 安装时却要开 WireGuard（连 SideStore 自己的小代理），
/// iPhone 同一时间只能开一个 VPN，所以先趁 Tailscale 开着把文件下好，再交给 SideStore。
/// [onProgress] 报告进度 0~1（电脑没说大小时按 [UpdateInfo.size] 算）。
Future<File> downloadUpdate(
  UpdateInfo info,
  Directory dir, {
  void Function(double progress)? onProgress,
  http.Client? client,
}) async {
  final url = info.url;
  if (url == null) throw const HttpException('电脑上还没有安装包');
  await dir.create(recursive: true);
  await for (final old in dir.list()) {
    if (old is File && old.path.toLowerCase().endsWith('.ipa')) {
      try {
        await old.delete();
      } on FileSystemException {
        // 删不掉就算了
      }
    }
  }
  final c = client ?? http.Client();
  final file = File('${dir.path}${Platform.pathSeparator}${info.fileName}');
  final part = File('${file.path}.part');
  try {
    final res = await c.send(http.Request('GET', Uri.parse(url))).timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      await res.stream.drain<void>();
      throw HttpException('电脑回复 ${res.statusCode}');
    }
    final total = res.contentLength ?? (info.size > 0 ? info.size : 0);
    final sink = part.openWrite();
    var got = 0;
    try {
      // 每一块数据最多等 30 秒：网断了不至于一直卡在"正在下载"
      await for (final chunk in res.stream.timeout(const Duration(seconds: 30))) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0) onProgress?.call((got / total).clamp(0.0, 1.0));
      }
    } finally {
      await sink.close();
    }
    if (total > 0 && got < total) throw const HttpException('没下载完整');
    await part.rename(file.path);
    return file;
  } catch (_) {
    if (await part.exists()) await part.delete();
    rethrow;
  } finally {
    if (client == null) c.close();
  }
}

/// 主页顶上的"有新版本"提示
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({
    super.key,
    required this.info,
    required this.onUpdate,
    required this.onAltStore,
    required this.onLater,
    this.progress,
  });

  final UpdateInfo info;

  /// 点了"SideStore"（在外面用）；[origin] 是按钮在屏幕上的位置（iPad 上"用其他 App 打开"的小窗从这里弹出）
  final void Function(Rect origin) onUpdate;

  /// 点了"AltStore"（在家用）
  final VoidCallback onAltStore;
  final VoidCallback onLater;

  /// 正在下载时的进度 0~1；null = 没在下载
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final mb = info.size > 0 ? '，${(info.size / 1024 / 1024).toStringAsFixed(1)} MB' : '';
    Widget button(String text, VoidCallback? onTap, {Key? key}) => NeuButton(
      key: key,
      onTap: onTap,
      height: 40,
      radius: 20,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Center(
        widthFactor: 1,
        child: Text(
          text,
          style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: Neu.strong),
        ),
      ),
    );
    return NeuBox(
      radius: 22,
      padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '有新版本：第 ${info.build} 版',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Neu.strong),
          ),
          const SizedBox(height: 3),
          Text('现在是第 $appBuild 版$mb', style: TextStyle(fontSize: 12, color: Neu.sub)),
          if (info.title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                info.title,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, color: Neu.text),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              progress == null
                  ? '在家点 AltStore。在外面点 SideStore：下载完选 SideStore 打开，安装前先开 WireGuard 里的 SideStore'
                  : '正在下载安装包… ${(progress! * 100).round()}%',
              style: TextStyle(fontSize: 12, color: Neu.sub),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              button('以后再说', onLater),
              const SizedBox(width: 10),
              button('AltStore', progress == null ? onAltStore : null, key: const ValueKey('update-altstore')),
              const SizedBox(width: 10),
              Builder(
                builder: (context) => button(
                  progress == null ? 'SideStore' : '下载中',
                  progress == null ? () => onUpdate(_rectOf(context)) : null,
                  key: const ValueKey('update-sidestore'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 某个控件在屏幕上的位置（逻辑像素，和 iOS 的 point 一样）
Rect _rectOf(BuildContext context) {
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.hasSize) return Rect.zero;
  return box.localToGlobal(Offset.zero) & box.size;
}
