import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'ui/neu.dart';

/// 这个 App 是第几版：GitHub 打包时填进来（--dart-define=SC_BUILD=第几次打包）。
/// 0 = 自己电脑上编译的开发版（界面编辑器也是），不提示更新。
const int appBuild = int.fromEnvironment('SC_BUILD');

/// 电脑上备好的最新安装包（遥控器自动从 GitHub 下载的）
class UpdateInfo {
  const UpdateInfo({required this.build, this.title = '', this.time, this.size = 0, this.url, this.problem});

  /// 第几版；0 = 电脑上还没有
  final int build;

  /// 这一版改了什么（打包时的提交说明）
  final String title;
  final DateTime? time;
  final int size;

  /// 给 AltStore 的下载地址
  final String? url;

  /// 电脑那边检查新版时遇到的问题（比如 GitHub 连不上）
  final String? problem;

  factory UpdateInfo.fromJson(Map<String, dynamic> m) => UpdateInfo(
    build: (m['build'] as num?)?.toInt() ?? 0,
    title: m['title'] as String? ?? '',
    time: DateTime.tryParse(m['time'] as String? ?? '')?.toLocal(),
    size: (m['size'] as num?)?.toInt() ?? 0,
    url: m['url'] as String?,
    problem: m['problem'] as String?,
  );

  /// 要不要提示更新：只有 iPhone/iPad 上、从 GitHub 打包的正式版，电脑上的又比自己新，才提示
  bool isNewerThan(int current, {TargetPlatform? platform}) =>
      current > 0 && build > current && url != null && (platform ?? defaultTargetPlatform) == TargetPlatform.iOS;

  /// 让 AltStore 下载并安装这个安装包的链接
  Uri get altStoreUri => Uri(scheme: 'altstore', host: 'install', queryParameters: {'url': url});
}

/// 主页顶上的"有新版本"提示
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({super.key, required this.info, required this.onUpdate, required this.onLater});

  final UpdateInfo info;
  final VoidCallback onUpdate;
  final VoidCallback onLater;

  @override
  Widget build(BuildContext context) {
    final mb = info.size > 0 ? '，${(info.size / 1024 / 1024).toStringAsFixed(1)} MB' : '';
    Widget button(String text, VoidCallback onTap, {Key? key}) => NeuButton(
      key: key,
      onTap: onTap,
      height: 40,
      radius: 20,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Center(
        widthFactor: 1,
        child: Text(
          text,
          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: Colors.white),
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
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Colors.white),
          ),
          const SizedBox(height: 3),
          Text('现在是第 $appBuild 版$mb', style: const TextStyle(fontSize: 12, color: Neu.sub)),
          if (info.title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                info.title,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12.5, color: Neu.text),
              ),
            ),
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text('点"更新"会打开 AltStore 自动安装（要连着家里的 Wi-Fi）', style: TextStyle(fontSize: 12, color: Neu.sub)),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [button('以后再说', onLater), const SizedBox(width: 12), button('更新', onUpdate)],
          ),
        ],
      ),
    );
  }
}
