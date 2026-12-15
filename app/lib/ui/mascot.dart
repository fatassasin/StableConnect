import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import 'neu.dart';

/// Reach 吉祥物的 5 个姿态（照 design/mascot-poses.js，用户画的界面图描成的矢量）。
/// 纯白剪影 + 线条；线条颜色和吉祥物后面的底色一样，看起来像"刻"出来的。
enum MascotPose {
  /// 打开 App：挥手
  wave,

  /// 主页：趴在实时画面卡片上沿
  peek,

  /// 照片存好了：欢呼
  cheer,

  /// 照片页空着：扒在空相框上
  photo,

  /// 连不上电脑：趴着睡觉
  sleep,
}

class Mascot extends StatelessWidget {
  const Mascot(this.pose, {super.key, this.width, this.height, this.line});

  final MascotPose pose;
  final double? width, height;

  /// 线条颜色 = 吉祥物身后的底色
  final Color? line;

  /// 设置页"外观 → 吉祥物"开关（默认开）
  static final enabled = ValueNotifier<bool>(true);
  static const _key = 'mascot';
  static const _storage = FlutterSecureStorage();

  static Future<void> load() async {
    try {
      enabled.value = await _storage.read(key: _key) != '0';
    } catch (_) {}
  }

  static Future<void> set(bool on) async {
    enabled.value = on;
    try {
      await _storage.write(key: _key, value: on ? '1' : '0');
    } catch (_) {}
  }

  static String _hex(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  /// 纵横比（宽 / 高），方便外面排版
  static double aspect(MascotPose p) {
    final b = _box[p]!.split(' ').map(double.parse).toList();
    return b[2] / b[3];
  }

  static const _box = {
    MascotPose.wave: '0 0 505 490',
    MascotPose.peek: '0 18 200 102',
    MascotPose.cheer: '0 18 200 186',
    MascotPose.photo: '0 10 404 392',
    MascotPose.sleep: '0 30 480 390',
  };

  static String _svg(MascotPose p, String l, bool light) {
    // 日间：白身子 + 深色线条（浅底上白线看不见）；夜间：浅灰身子，线条 = 身后底色
    final w = light ? '#ffffff' : '#f4f4f6';
    final s = light ? '#c2c4cc' : '#c9cad3';
    final starFill = light ? '#b5b7c0' : w;
    String ln(String d, num width) =>
        '<path d="$d" fill="none" stroke="$l" stroke-width="$width" stroke-linecap="round" stroke-linejoin="round"/>';
    String star(num x, num y, num k) =>
        '<path transform="translate($x $y) scale($k)" '
        'd="M0-10C1.2-3 3-1.2 10 0C3 1.2 1.2 3 0 10C-1.2 3-3 1.2-10 0C-3-1.2-1.2-3 0-10Z" fill="$starFill"/>';
    // 字母 Z（左下角在 x,y），高 60
    String z(num x, num y) => '<path d="M$x ${y - 60}h48v11l-31 38h32v11h-52v-11l31-38h-28z" fill="$s"/>';

    return switch (p) {
      MascotPose.wave =>
        '<g fill="$w"><ellipse cx="225" cy="190" rx="190" ry="152"/>'
            '<path d="M318 300C396 276 428 208 390 122" fill="none" stroke="$w" stroke-width="72" stroke-linecap="round"/>'
            '<path d="M40 290L380 296L360 420L92 420Z"/><circle cx="352" cy="330" r="44"/>'
            '<circle cx="64" cy="326" r="44"/><circle cx="128" cy="410" r="44"/>'
            '<circle cx="222" cy="422" r="50"/><circle cx="322" cy="404" r="48"/></g>'
            '${ln('M375 108C382 190 360 262 292 290', 10)}'
            '${ln('M62 278C95 284 115 318 190 326C222 328 248 322 266 314', 10)}'
            '${ln('M112 202q37-44 74 0M243 202q37-44 74 0', 14)}'
            '<path d="M402 62q30 12 40 45M432 22q55 25 55 85" fill="none" stroke="$w" stroke-width="15" '
            'stroke-linecap="round"/>',
      MascotPose.peek =>
        '<g fill="$w"><path d="M28 100A72 76 0 0 1 172 100Z"/><circle cx="24" cy="100" r="18"/>'
            '<circle cx="176" cy="100" r="18"/></g>${ln('M64 72q12-14 24 0M112 72q12-14 24 0', 7)}',
      MascotPose.cheer =>
        '<g fill="$w"><circle cx="100" cy="88" r="58"/><rect x="42" y="88" width="116" height="66"/>'
            '<circle cx="60" cy="152" r="21"/><circle cx="86" cy="164" r="22"/><circle cx="114" cy="164" r="22"/>'
            '<circle cx="140" cy="152" r="21"/>'
            '<path d="M52 132C30 136 18 124 18 104M148 132C170 136 182 124 182 104" fill="none" stroke="$w" '
            'stroke-width="30" stroke-linecap="round"/></g>'
            '${ln('M42 117h14M144 117h14', 5)}${ln('M68 96q11-13 22 0M110 96q11-13 22 0', 6)}'
            '${star(22, 60, 1.1)}${star(178, 36, 1.6)}${star(156, 52, .8)}${star(166, 76, .8)}',
      MascotPose.photo =>
        '<g fill="$w"><ellipse cx="190" cy="108" rx="92" ry="88"/>'
            '<circle cx="148" cy="182" r="20"/><circle cx="180" cy="190" r="20"/><circle cx="212" cy="190" r="20"/>'
            '<circle cx="242" cy="184" r="20"/><circle cx="270" cy="168" r="22"/><circle cx="286" cy="146" r="17"/></g>'
            '<ellipse cx="172" cy="148" rx="9" ry="13" fill="$l"/><ellipse cx="216" cy="148" rx="9" ry="13" fill="$l"/>'
            '<g fill="none" stroke="#9b9ca4" stroke-width="5" stroke-linecap="round" stroke-linejoin="round">'
            '<rect x="24" y="214" width="356" height="176" rx="14"/>'
            '<path d="M92 362l60-62 50 52 32-30 52 40"/><circle cx="258" cy="272" r="15"/></g>'
            '<g fill="$w"><circle cx="130" cy="210" r="21"/><circle cx="280" cy="210" r="21"/></g>',
      MascotPose.sleep =>
        '<g fill="$s"><path d="M52 345C48 222 128 142 224 142C322 142 392 214 390 330V350H52Z"/>'
            '<rect x="16" y="312" width="196" height="92" rx="46"/></g>'
            '${ln('M40 330C92 306 150 312 196 334', 10)}'
            '<rect x="146" y="334" width="258" height="78" rx="39" fill="$s" stroke="$l" stroke-width="10"/>'
            '${ln('M118 274q22 22 44 0M228 274q22 22 44 0', 9)}'
            '${z(336, 118)}${z(404, 70)}',
    };
  }

  @override
  Widget build(BuildContext context) => SvgPicture.string(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="${_box[pose]}">${_svg(pose, _hex(Neu.light ? Neu.p.mascotLine : line ?? Neu.p.mascotLine), Neu.light)}</svg>',
    width: width,
    height: height,
    fit: BoxFit.contain,
  );
}
