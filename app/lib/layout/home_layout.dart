import 'package:material_ui/material_ui.dart';

// ═══════════════════════════════════════════════════════════════════════════
// 主页布局：分组 + 按钮，全部是数据（不是写死在代码里的）。
// 在 App 的"编辑主页"里拖拽调整，保存到电脑的 data\layout.json，所有设备共用。
//
// 按钮能做的事（action）只能从下面的"功能清单"里选；新的功能要改代码。
// ═══════════════════════════════════════════════════════════════════════════

/// 一个功能：按钮默认叫什么、默认什么图标、属于哪一类（"添加按钮"时按类列出来）
class ActionDef {
  const ActionDef(this.id, this.label, this.icon, this.category);

  final String id;
  final String label;
  final String icon;
  final String category;
}

/// 电脑上配置的程序（config.json 的 Apps）对应的功能 id 是 "app:程序名"
const appPrefix = 'app:';

String appAction(String name) => '$appPrefix$name';

const builtInActions = <ActionDef>[
  ActionDef('lock', '锁屏', 'lock', '电源'),
  ActionDef('monitor-off', '关显示器', 'monitor_off', '电源'),
  ActionDef('sleep', '睡眠', 'sleep', '电源'),
  ActionDef('shutdown', '关机', 'power', '电源'),
  ActionDef('shutdown-cancel', '取消关机', 'cancel', '电源'),
  ActionDef('vol-down', '音量 −', 'volume_down', '声音和播放'),
  ActionDef('vol-up', '音量 +', 'volume_up', '声音和播放'),
  ActionDef('mute', '静音', 'volume_off', '声音和播放'),
  ActionDef('prev', '上一首', 'skip_previous', '声音和播放'),
  ActionDef('playpause', '播放/暂停', 'play_pause', '声音和播放'),
  ActionDef('next', '下一首', 'skip_next', '声音和播放'),
  ActionDef('clip-send', '发到电脑', 'upload', '剪贴板和屏幕'),
  ActionDef('clip-fetch', '拿到手机', 'download', '剪贴板和屏幕'),
  ActionDef('screenshot', '截图', 'screenshot', '剪贴板和屏幕'),
  ActionDef('photo-up', '照片传到电脑', 'photo_up', '照片和视频'),
  ActionDef('photo-down', '从电脑收照片', 'photo_down', '照片和视频'),
];

/// 找功能。程序类的功能只有电脑上还配置着这个程序时才算存在
ActionDef? findAction(String id, List<String> apps) {
  if (id.startsWith(appPrefix)) {
    final name = id.substring(appPrefix.length);
    return apps.contains(name) ? ActionDef(id, name, 'apps', '打开程序') : null;
  }
  for (final a in builtInActions) {
    if (a.id == id) return a;
  }
  return null;
}

/// 能选的图标（存的是名字，换设备也一样）。都用圆角线条风格，和 Reach 自己的图标一致
const iconChoices = <String, IconData>{
  'lock': Icons.lock_outline_rounded,
  'lock_open': Icons.lock_open_rounded,
  'monitor_off': Icons.desktop_access_disabled_rounded,
  'monitor': Icons.desktop_windows_outlined,
  'sleep': Icons.bedtime_outlined,
  'power': Icons.power_settings_new_rounded,
  'restart': Icons.restart_alt_rounded,
  'cancel': Icons.cancel_outlined,
  'volume_down': Icons.volume_down_rounded,
  'volume_up': Icons.volume_up_rounded,
  'volume_off': Icons.volume_off_rounded,
  'skip_previous': Icons.skip_previous_rounded,
  'play_pause': Icons.play_arrow_rounded,
  'pause': Icons.pause_rounded,
  'skip_next': Icons.skip_next_rounded,
  'music': Icons.music_note_outlined,
  'headphones': Icons.headphones_outlined,
  'upload': Icons.upload_rounded,
  'download': Icons.download_rounded,
  'clipboard': Icons.content_paste_rounded,
  'copy': Icons.content_copy_rounded,
  'live': Icons.live_tv_outlined,
  'screenshot': Icons.screenshot_monitor_outlined,
  'camera': Icons.photo_camera_outlined,
  'photo_up': Icons.add_photo_alternate_outlined,
  'photo_down': Icons.photo_library_outlined,
  'apps': Icons.apps_rounded,
  'folder': Icons.folder_outlined,
  'web': Icons.public_rounded,
  'terminal': Icons.terminal_rounded,
  'code': Icons.code_rounded,
  'game': Icons.sports_esports_outlined,
  'movie': Icons.movie_outlined,
  'chat': Icons.chat_bubble_outline_rounded,
  'mail': Icons.mail_outline_rounded,
  'calendar': Icons.calendar_month_outlined,
  'settings': Icons.settings_outlined,
  'tune': Icons.tune_rounded,
  'star': Icons.star_outline_rounded,
  'favorite': Icons.favorite_outline_rounded,
  'bolt': Icons.bolt_outlined,
  'home': Icons.home_outlined,
  'lightbulb': Icons.lightbulb_outline_rounded,
  'keyboard': Icons.keyboard_outlined,
  'mouse': Icons.mouse_outlined,
  'phone': Icons.phone_iphone_rounded,
  'cloud': Icons.cloud_outlined,
  'download_done': Icons.download_done_rounded,
  'timer': Icons.timer_outlined,
  'rocket': Icons.rocket_launch_outlined,
};

IconData iconFor(String? name) => iconChoices[name] ?? Icons.circle_outlined;

// ── 布局数据 ──────────────────────────────────────────────────────────────

class LayoutItem {
  const LayoutItem({required this.action, this.label, this.icon, this.hidden = false});

  final String action;

  /// 自己改的名字 / 图标（null = 用功能默认的）
  final String? label;
  final String? icon;

  /// 隐藏起来不显示（不删，随时能再打开）
  final bool hidden;

  LayoutItem copyWith({String? label, String? icon, bool? hidden, bool resetLabel = false, bool resetIcon = false}) =>
      LayoutItem(
        action: action,
        label: resetLabel ? null : (label ?? this.label),
        icon: resetIcon ? null : (icon ?? this.icon),
        hidden: hidden ?? this.hidden,
      );

  Map<String, dynamic> toJson() => {
    'action': action,
    if (label != null) 'label': label,
    if (icon != null) 'icon': icon,
    if (hidden) 'hidden': true,
  };

  static LayoutItem? fromJson(Object? j) {
    if (j is! Map) return null;
    final action = j['action'];
    if (action is! String || action.isEmpty) return null;
    final label = j['label'];
    final icon = j['icon'];
    return LayoutItem(
      action: action,
      label: label is String && label.trim().isNotEmpty ? label : null,
      icon: icon is String && iconChoices.containsKey(icon) ? icon : null,
      hidden: j['hidden'] == true,
    );
  }
}

class LayoutSection {
  const LayoutSection({required this.title, this.items = const [], this.apps = false});

  final String title;
  final List<LayoutItem> items;

  /// 电脑上新加的程序自动放进这个分组
  final bool apps;

  LayoutSection copyWith({String? title, List<LayoutItem>? items}) =>
      LayoutSection(title: title ?? this.title, items: items ?? this.items, apps: apps);

  Map<String, dynamic> toJson() => {
    'title': title,
    if (apps) 'apps': true,
    'items': [for (final i in items) i.toJson()],
  };

  static LayoutSection? fromJson(Object? j) {
    if (j is! Map) return null;
    final title = j['title'];
    return LayoutSection(
      title: title is String ? title : '',
      apps: j['apps'] == true,
      items: [for (final i in (j['items'] is List ? j['items'] as List : const [])) ?LayoutItem.fromJson(i)],
    );
  }
}

class HomeLayout {
  const HomeLayout(this.sections);

  final List<LayoutSection> sections;

  static const version = 1;

  /// 出厂布局（和以前写死的主页一样）
  static final HomeLayout defaults = HomeLayout([
    LayoutSection(title: '电源', items: _items(['lock', 'monitor-off', 'sleep', 'shutdown', 'shutdown-cancel'])),
    LayoutSection(title: '声音和播放', items: _items(['vol-down', 'vol-up', 'mute', 'prev', 'playpause', 'next'])),
    LayoutSection(title: '剪贴板和屏幕', items: _items(['clip-send', 'clip-fetch', 'screenshot'])),
    LayoutSection(title: '照片和视频', items: _items(['photo-up', 'photo-down'])),
    const LayoutSection(title: '打开程序', apps: true),
  ]);

  /// 布局格式里"功能"的版本：2 = 加了照片和视频、实时画面挪到主页顶上（不再是按钮）
  static const features = 2;

  static List<LayoutItem> _items(List<String> ids) => [for (final id in ids) LayoutItem(action: id)];

  Map<String, dynamic> toJson() => {
    'version': version,
    'features': features,
    'sections': [for (final s in sections) s.toJson()],
  };

  /// 解析失败（或者是看不懂的新版本格式）返回 null，调用的地方用默认布局
  static HomeLayout? fromJson(Object? j) {
    if (j is! Map || j['sections'] is! List) return null;
    final v = j['version'];
    if (v is num && v > version) return null;
    var layout = HomeLayout([for (final s in j['sections'] as List) ?LayoutSection.fromJson(s)]);
    final f = j['features'];
    if (f is! num || f < 2) layout = layout._upgradeTo2();
    return layout;
  }

  /// 老布局：去掉"实时画面"按钮（挪到主页顶上了），在"打开程序"前面加上"照片和视频"
  HomeLayout _upgradeTo2() {
    final list = [
      for (final s in sections)
        s.copyWith(
          items: [
            for (final i in s.items)
              if (i.action != 'live') i,
          ],
        ),
    ];
    if (!referenced.contains('photo-up') && !referenced.contains('photo-down')) {
      final at = list.indexWhere((s) => s.apps);
      list.insert(at < 0 ? list.length : at, LayoutSection(title: '照片和视频', items: _items(['photo-up', 'photo-down'])));
    }
    return HomeLayout(list);
  }

  /// 布局里提到过的所有功能（包括隐藏的）
  Set<String> get referenced => {
    for (final s in sections)
      for (final i in s.items) i.action,
  };

  /// 电脑上有、但布局里还没出现过的程序，补进"打开程序"分组（编辑时用，补完就是明确的按钮了）
  HomeLayout withNewApps(List<String> apps) {
    final missing = [
      for (final a in apps)
        if (!referenced.contains(appAction(a))) LayoutItem(action: appAction(a)),
    ];
    if (missing.isEmpty) return this;
    final index = sections.indexWhere((s) => s.apps);
    if (index < 0) return this; // "打开程序"分组被删了：新程序不自动出现，可以在"添加按钮"里手动加
    final list = [...sections];
    list[index] = list[index].copyWith(items: [...list[index].items, ...missing]);
    return HomeLayout(list);
  }
}

/// 主页真正要画出来的东西：去掉隐藏的、电脑上已经没有的；空的分组不显示
class ShownButton {
  const ShownButton(this.def, this.label, this.icon);

  final ActionDef def;
  final String label;
  final IconData icon;
}

List<(String, List<ShownButton>)> resolveLayout(HomeLayout layout, List<String> apps) {
  final full = layout.withNewApps(apps);
  return [
    for (final s in full.sections)
      if (_shown(s, apps) case final buttons when buttons.isNotEmpty) (s.title, buttons),
  ];
}

List<ShownButton> _shown(LayoutSection s, List<String> apps) => [
  for (final i in s.items)
    if (!i.hidden)
      if (findAction(i.action, apps) case final def?)
        ShownButton(def, i.label ?? def.label, iconFor(i.icon ?? def.icon)),
];
