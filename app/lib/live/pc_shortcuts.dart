import 'dart:math' show max;
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../layout/layout_editor_screen.dart' show showManageApps;
import '../screens/screenshot_screen.dart';
import '../ui/line_icons.dart';
import '../ui/adaptive.dart';
import '../ui/neu.dart';
import '../ui/sfx.dart';
import '../ui/sheet_parts.dart';
import 'power_countdown.dart';
import 'shortcuts.dart' show keyLabel, modifierKeys, hardwareKeyName;

// 顶部工具栏"快捷键"（四个方块）：点开是一列常用组合键（显示桌面、切换窗口……），点一个电脑上就按一下。
// 除了组合键也能放"电脑操作"：电源（锁屏、关机、重启……）、打开程序、剪贴板和截图、声音和播放。
// 编辑页：开关、按住 ≡ 拖动排序、点一行修改、自己添加（名字 + 按住的键 + 再按的键 + 图标，或者选一个电脑操作）。
// 列表存在电脑上（data\prefs-pckeys.json），iPhone、iPad、界面编辑器各存各的

/// 一个快捷键：名字、按键（比如 ['ctrl', 'shift', 'esc']）或者一个电脑操作（[op]）、图标、在不在菜单里显示。
/// 自带的也能删（"恢复默认"能找回来）
class PcShortcut {
  PcShortcut(this.name, this.keys, this.icon, {this.on = true, this.op, this.delay});

  /// 电脑操作（不是按键）
  PcShortcut.op(String op, {String? name, String? icon, this.on = true, this.delay})
    : op = op,
      keys = const [],
      name = name ?? pcOpLabel(op),
      icon = icon ?? pcOpFor(op)?.icon ?? 'apps';

  String name;
  List<String> keys;
  String icon;
  bool on;

  /// 电脑操作的 id（见 [pcOps]；打开程序是 "app:程序名"）。null = 按键
  String? op;

  /// 关机 / 重启：倒计时几秒（在这个快捷键的修改窗口里填；null = 5，0 = 马上关）
  int? delay;

  int get powerDelay => delay ?? 5;

  IconData get iconData => pcShortcutIcon(icon);

  /// 菜单右边的灰字：Ctrl+Shift+Esc；电脑操作写它属于哪一类（电源、打开程序……）
  /// 关机 / 重启再写倒计时：电源 · 5 秒后
  String get combo => op == null
      ? keys.map(keyLabel).join('+')
      : isPowerOp(op)
      ? '${pcOpGroup(op!)} · ${powerDelay == 0 ? '马上' : '${powerCountdownText(powerDelay)}后'}'
      : pcOpGroup(op!);

  Map<String, dynamic> toJson() => {'n': name, 'k': keys, 'i': icon, 'on': on, 'o': ?op, 'd': ?delay};

  static PcShortcut? fromJson(Object? v) {
    if (v is! Map) return null;
    final keys = [for (final k in (v['k'] as List? ?? [])) '$k'];
    final op = v['o'] is String && pcOpKnown(v['o'] as String) ? v['o'] as String : null;
    if (keys.isEmpty && op == null) return null;
    final n = (v['n'] as String? ?? '').trim();
    return PcShortcut(
      n.isNotEmpty
          ? n
          : op != null
          ? pcOpLabel(op)
          : keys.map(keyLabel).join(' + '),
      op != null ? const [] : keys,
      pcShortcutIconIds.contains(v['i']) ? v['i'] as String : 'star',
      on: v['on'] as bool? ?? true,
      op: op,
      delay: switch (v['d']) {
        final int d when d >= 0 && isPowerOp(op) => d,
        _ => null,
      },
    );
  }

  PcShortcut copy() => PcShortcut(name, [...keys], icon, on: on, op: op, delay: delay);
}

/// 关机、重启（有倒计时）
bool isPowerOp(String? op) => op == 'shutdown' || op == 'restart';

// ── 电脑操作（不是按键） ──────────────────────────────────────────────────────

/// 一个电脑操作：id、名字、默认图标、分类
class PcOp {
  const PcOp(this.id, this.label, this.icon, this.group);

  final String id, label, icon, group;
}

/// 快捷键里能放的电脑操作（打开程序另外按电脑上配置的程序列出来）
const pcOps = <PcOp>[
  PcOp('lock', '锁屏', 'lock', '电源'),
  PcOp('monitor-off', '关显示器', 'monitoroff', '电源'),
  PcOp('sleep', '睡眠', 'sleep', '电源'),
  PcOp('shutdown', '关机', 'power', '电源'),
  PcOp('restart', '重启', 'restart', '电源'),
  PcOp('logoff', '注销', 'logout', '电源'),
  PcOp('shutdown-cancel', '取消关机 / 重启', 'cancel', '电源'),
  PcOp('clip-send', '剪贴板发到电脑', 'upload', '剪贴板和截图'),
  PcOp('clip-fetch', '电脑剪贴板拿到手机', 'download', '剪贴板和截图'),
  PcOp('screenshot', '截一张电脑屏幕', 'image', '剪贴板和截图'),
  PcOp('mute', '静音', 'volmute', '声音和播放'),
  PcOp('vol-down', '音量 −', 'voldown', '声音和播放'),
  PcOp('vol-up', '音量 +', 'volume', '声音和播放'),
  PcOp('playpause', '播放 / 暂停', 'playpause', '声音和播放'),
  PcOp('prev', '上一首', 'prev', '声音和播放'),
  PcOp('next', '下一首', 'next', '声音和播放'),
];

/// 电脑操作的分类（编辑页上按这个顺序列）
const pcOpGroups = ['电源', '打开程序', '剪贴板和截图', '声音和播放'];

const _appOp = 'app:';

String pcAppOp(String name) => '$_appOp$name';

PcOp? pcOpFor(String id) {
  if (id.startsWith(_appOp)) return PcOp(id, id.substring(_appOp.length), 'apps', '打开程序');
  for (final o in pcOps) {
    if (o.id == id) return o;
  }
  return null;
}

bool pcOpKnown(String id) => pcOpFor(id) != null;
String pcOpLabel(String id) => pcOpFor(id)?.label ?? id;
String pcOpGroup(String id) => pcOpFor(id)?.group ?? '';

/// 执行一个电脑操作。注销、睡眠先问一次；关机、重启弹倒计时（[powerDelay] 秒）。
/// 返回出错提示（null = 好了，或者取消了）
Future<String?> runPcOp(BuildContext context, RemoteApi api, String op, {int powerDelay = 5}) async {
  Future<bool> confirm(String title, String body, String ok) async =>
      await showDialog<bool>(
        context: context,
        useRootNavigator: false, // 弹在 App 自己里面（模拟器里不跑到手机框外面）
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ok)),
          ],
        ),
      ) ??
      false;

  HapticFeedback.lightImpact();
  try {
    if (op.startsWith(_appOp)) {
      await api.launchApp(op.substring(_appOp.length));
      return null;
    }
    switch (op) {
      case 'lock':
        await api.lock();
      case 'monitor-off':
        await api.monitorOff();
      case 'sleep':
        if (await confirm('让电脑睡眠？', '睡眠后要在电脑上按键或按电源键唤醒，手机连不上它。', '睡眠')) await api.sleep();
      case 'shutdown' || 'restart':
        return await runPowerOff(context, api, restart: op == 'restart', seconds: powerDelay);
      case 'logoff':
        if (await confirm('注销电脑？', '没保存的东西会丢；注销后遥控器也会退出，要在电脑上重新登录才能再连。', '注销')) await api.logoff();
      case 'shutdown-cancel':
        await api.cancelShutdown();
      case 'clip-send':
        final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
        if (text.isEmpty) return '手机剪贴板里没有文字';
        await api.setClipboard(text);
      case 'clip-fetch':
        final text = await api.getClipboard();
        if (text.isEmpty) return '电脑剪贴板里没有文字';
        await Clipboard.setData(ClipboardData(text: text));
      case 'screenshot':
        if (context.mounted) {
          await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ScreenshotScreen(api: api)));
        }
      case 'mute':
        await api.key('mute');
      case 'vol-down':
        await api.key('down', times: 2);
      case 'vol-up':
        await api.key('up', times: 2);
      case 'playpause' || 'prev' || 'next':
        await api.key(op);
    }
    return null;
  } on ApiException catch (e) {
    return e.message;
  } catch (e) {
    return '$e';
  }
}

/// 选图标页上的分组：组名 → [图标名, 图标]
const pcShortcutIconGroups = <(String, List<(String, IconData)>)>[
  (
    '窗口',
    [
      ('desktop', Icons.desktop_windows_outlined),
      ('windows', Icons.filter_none),
      ('maximize', Icons.open_in_full),
      ('minimize', Icons.minimize),
      ('close', Icons.cancel_presentation_outlined),
      ('split', Icons.vertical_split_outlined),
      ('newwindow', Icons.open_in_new),
      ('vdesktop', Icons.view_carousel_outlined),
      ('sidebar', Icons.view_sidebar_outlined),
      ('columns', Icons.view_column_outlined),
      ('dashboard', Icons.dashboard_outlined),
      ('splitscreen', Icons.splitscreen_outlined),
      ('pip', Icons.picture_in_picture_alt),
      ('shrink', Icons.close_fullscreen),
      ('layers', Icons.layers_outlined),
      ('monitor', Icons.monitor),
    ],
  ),
  (
    '编辑',
    [
      ('copy', Icons.content_copy),
      ('paste', Icons.content_paste),
      ('cut', Icons.content_cut),
      ('undo', Icons.undo),
      ('redo', Icons.redo),
      ('selectall', Icons.select_all),
      ('save', Icons.save_outlined),
      ('search', Icons.search),
      ('edit', Icons.edit_outlined),
      ('delete', Icons.delete_outline),
      ('replace', Icons.find_replace),
      ('text', Icons.text_fields),
      ('bold', Icons.format_bold),
      ('italic', Icons.format_italic),
      ('underline', Icons.format_underlined),
      ('list', Icons.format_list_bulleted),
    ],
  ),
  (
    '系统',
    [
      ('taskmgr', Icons.monitor_heart_outlined),
      ('settings', Icons.settings_outlined),
      ('folder', Icons.folder_outlined),
      ('language', Icons.language),
      ('screenshot', Icons.crop),
      ('notice', Icons.notifications_none),
      ('emoji', Icons.emoji_emotions_outlined),
      ('terminal', Icons.terminal),
      ('keyboard', Icons.keyboard_outlined),
      ('mouse', Icons.mouse_outlined),
      ('wifi', Icons.wifi),
      ('bluetooth', Icons.bluetooth),
      ('brightness', Icons.brightness_6_outlined),
      ('storage', Icons.storage_outlined),
      ('chip', Icons.memory),
      ('tools', Icons.build_outlined),
    ],
  ),
  (
    '网页',
    [
      ('refresh', Icons.refresh),
      ('newtab', Icons.tab),
      ('back', Icons.arrow_back),
      ('forward', Icons.arrow_forward),
      ('home', Icons.home_outlined),
      ('zoomin', Icons.zoom_in),
      ('zoomout', Icons.zoom_out),
      ('fullscreen', Icons.fullscreen),
      ('bookmark', Icons.bookmark_border),
      ('history', Icons.history),
      ('link', Icons.link),
      ('closetab', Icons.close),
      ('private', Icons.visibility_off_outlined),
      ('translate', Icons.translate),
      ('cart', Icons.shopping_cart_outlined),
      ('totop', Icons.vertical_align_top),
    ],
  ),
  (
    '媒体',
    [
      ('play', Icons.play_arrow_outlined),
      ('pause', Icons.pause),
      ('next', Icons.skip_next_outlined),
      ('prev', Icons.skip_previous_outlined),
      ('mic', Icons.mic_none),
      ('camera', Icons.videocam_outlined),
      ('music', Icons.music_note_outlined),
      ('volume', Icons.volume_up_outlined),
      ('stop', Icons.stop_outlined),
      ('rewind', Icons.fast_rewind_outlined),
      ('fastforward', Icons.fast_forward_outlined),
      ('repeat', Icons.repeat),
      ('shuffle', Icons.shuffle),
      ('headphones', Icons.headphones_outlined),
      ('micoff', Icons.mic_off_outlined),
      ('record', Icons.radio_button_checked),
      ('cameraoff', Icons.videocam_off_outlined),
      ('photo', Icons.photo_camera_outlined),
      ('subtitles', Icons.subtitles_outlined),
      ('movie', Icons.movie_outlined),
      ('tv', Icons.tv),
      ('cast', Icons.cast),
      ('equalizer', Icons.equalizer),
      ('speed', Icons.speed),
    ],
  ),
  (
    '电源',
    [
      ('lock', Icons.lock_outline),
      ('power', Icons.power_settings_new),
      ('restart', Icons.restart_alt),
      ('sleep', Icons.bedtime_outlined),
      ('monitoroff', Icons.desktop_access_disabled_outlined),
      ('logout', Icons.logout),
      ('cancel', Icons.block),
      ('timer', Icons.timer_outlined),
    ],
  ),
  (
    '传输和声音',
    [
      ('upload', Icons.upload_outlined),
      ('download', Icons.download_outlined),
      ('clipboard', Icons.assignment_outlined),
      ('image', Icons.image_outlined),
      ('volmute', Icons.volume_off_outlined),
      ('voldown', Icons.volume_down_outlined),
      ('playpause', Icons.play_circle_outline),
      ('apps', Icons.apps),
      ('share', Icons.share_outlined),
      ('send', Icons.send_outlined),
      ('sync', Icons.sync),
      ('attach', Icons.attach_file),
      ('cloud', Icons.cloud_outlined),
      ('cloudup', Icons.cloud_upload_outlined),
      ('clouddown', Icons.cloud_download_outlined),
      ('qrcode', Icons.qr_code),
    ],
  ),
  (
    '文件和办公',
    [
      ('file', Icons.insert_drive_file_outlined),
      ('document', Icons.description_outlined),
      ('folderopen', Icons.folder_open),
      ('newfolder', Icons.create_new_folder_outlined),
      ('archive', Icons.archive_outlined),
      ('pdf', Icons.picture_as_pdf_outlined),
      ('table', Icons.table_chart_outlined),
      ('chart', Icons.bar_chart),
      ('slideshow', Icons.slideshow),
      ('print', Icons.print_outlined),
      ('calculator', Icons.calculate_outlined),
      ('note', Icons.sticky_note_2_outlined),
      ('mail', Icons.mail_outline),
      ('calendar', Icons.event_outlined),
      ('book', Icons.menu_book_outlined),
      ('work', Icons.work_outline),
    ],
  ),
  (
    '按键和方向',
    [
      ('up', Icons.arrow_upward),
      ('down', Icons.arrow_downward),
      ('pageup', Icons.keyboard_double_arrow_up),
      ('pagedown', Icons.keyboard_double_arrow_down),
      ('first', Icons.first_page),
      ('last', Icons.last_page),
      ('swaph', Icons.swap_horiz),
      ('swapv', Icons.swap_vert),
      ('enter', Icons.keyboard_return),
      ('tab', Icons.keyboard_tab),
      ('backspace', Icons.backspace_outlined),
      ('space', Icons.space_bar),
      ('move', Icons.open_with),
      ('rotateleft', Icons.rotate_left),
      ('rotateright', Icons.rotate_right),
      ('command', Icons.keyboard_command_key),
    ],
  ),
  (
    '时间和安全',
    [
      ('clock', Icons.schedule),
      ('alarm', Icons.alarm),
      ('hourglass', Icons.hourglass_empty),
      ('battery', Icons.battery_charging_full),
      ('unlock', Icons.lock_open),
      ('key', Icons.key_outlined),
      ('shield', Icons.shield_outlined),
      ('eye', Icons.visibility_outlined),
    ],
  ),
  (
    '软件和开发',
    [
      ('ai', Icons.auto_awesome_outlined),
      ('robot', Icons.smart_toy_outlined),
      ('braces', Icons.data_object),
      ('bug', Icons.bug_report_outlined),
      ('extension', Icons.extension_outlined),
      ('rocket', Icons.rocket_launch_outlined),
      ('bolt', Icons.bolt),
      ('bulb', Icons.lightbulb_outline),
      ('palette', Icons.palette_outlined),
      ('brush', Icons.brush_outlined),
      ('ruler', Icons.straighten),
      ('eyedropper', Icons.colorize),
      ('science', Icons.science_outlined),
      ('server', Icons.dns_outlined),
      ('map', Icons.map_outlined),
      ('database', Icons.schema_outlined),
    ],
  ),
  (
    '数字和符号',
    [
      ('one', Icons.looks_one_outlined),
      ('two', Icons.looks_two_outlined),
      ('three', Icons.looks_3_outlined),
      ('four', Icons.looks_4_outlined),
      ('five', Icons.looks_5_outlined),
      ('six', Icons.looks_6_outlined),
      ('hash', Icons.tag),
      ('at', Icons.alternate_email),
      ('add', Icons.add),
      ('remove', Icons.remove),
      ('check', Icons.check),
      ('help', Icons.help_outline),
    ],
  ),
  (
    '其他',
    [
      ('star', Icons.star_border),
      ('heart', Icons.favorite_border),
      ('flag', Icons.outlined_flag),
      ('code', Icons.code),
      ('game', Icons.sports_esports_outlined),
      ('chat', Icons.chat_bubble_outline),
      ('pin', Icons.place_outlined),
      ('grid', Icons.grid_view),
      ('user', Icons.person_outline),
      ('group', Icons.group_outlined),
      ('phone', Icons.phone_outlined),
      ('like', Icons.thumb_up_outlined),
      ('sun', Icons.light_mode_outlined),
      ('moon', Icons.dark_mode_outlined),
      ('fire', Icons.local_fire_department_outlined),
      ('leaf', Icons.eco_outlined),
      ('coffee', Icons.coffee_outlined),
      ('food', Icons.restaurant),
      ('pet', Icons.pets),
      ('gift', Icons.card_giftcard),
      ('car', Icons.directions_car_outlined),
      ('plane', Icons.flight),
      ('trophy', Icons.emoji_events_outlined),
      ('party', Icons.celebration_outlined),
    ],
  ),
];

final Map<String, IconData> _iconById = {
  for (final (_, icons) in pcShortcutIconGroups)
    for (final (id, icon) in icons) id: icon,
};

Set<String> get pcShortcutIconIds => _iconById.keys.toSet();

IconData pcShortcutIcon(String id) => _iconById[id] ?? Icons.star_border;

/// 存取：电脑上一份（各设备共用），手机上一份（连不上电脑时用）
class PcShortcutStore {
  PcShortcutStore._();

  static const _name = 'pckeys';
  static const _storage = FlutterSecureStorage();

  /// 自带的：前 4 个默认显示，后 3 个默认关着
  static List<PcShortcut> defaults() => [
    PcShortcut('显示桌面', ['win', 'd'], 'desktop'),
    PcShortcut('切换窗口', ['alt', 'tab'], 'windows'),
    PcShortcut('任务管理器', ['ctrl', 'shift', 'esc'], 'taskmgr'),
    PcShortcut('截图', ['win', 'shift', 's'], 'screenshot'),
    PcShortcut('打开文件夹', ['win', 'e'], 'folder', on: false),
    PcShortcut('关闭窗口', ['alt', 'f4'], 'close', on: false),
    PcShortcut('切换输入法', ['win', 'space'], 'language', on: false),
  ];

  static List<PcShortcut> _parse(Object? m) {
    final list = m is Map ? m['list'] : null;
    if (list is! List) return defaults();
    return [for (final v in list) ?PcShortcut.fromJson(v)];
  }

  static Future<List<PcShortcut>> load(RemoteApi? api) async {
    if (api != null) {
      try {
        final m = await api.prefs(_name);
        if (m != null) {
          await _storage.write(key: _name, value: jsonEncode(m));
          return _parse(m);
        }
      } catch (_) {
        // 连不上电脑：用手机上存的
      }
    }
    try {
      final raw = await _storage.read(key: _name);
      if (raw != null) return _parse(jsonDecode(raw));
    } catch (_) {}
    return defaults();
  }

  static Future<void> save(RemoteApi? api, List<PcShortcut> list) async {
    final m = {
      'v': 1,
      'list': [for (final s in list) s.toJson()],
    };
    try {
      await _storage.write(key: _name, value: jsonEncode(m));
    } catch (_) {}
    try {
      await api?.savePrefs(_name, m);
    } catch (_) {}
  }
}

/// 一组按键用平的小标签显示（只是看，不能按，所以不做成凸起的键帽）：Ctrl + Shift + Esc
class KeyLabels extends StatelessWidget {
  const KeyLabels(this.keys, {super.key, this.dim = false, this.large = false});

  final List<String> keys;
  final bool dim;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final color = dim ? Neu.faint : Neu.sub;
    // 一行排开；地方不够时整体缩小一点（不折成两行，列表每行一样高）
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          for (var i = 0; i < keys.length; i++) ...[
            if (i > 0)
              Text(
                '+',
                style: TextStyle(color: Neu.faint, fontSize: large ? 14 : 11),
              ),
            Container(
              padding: EdgeInsets.symmetric(horizontal: large ? 9 : 6, vertical: large ? 4 : 2),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(large ? 8 : 6),
                border: Border.all(color: Neu.faint.withValues(alpha: 0.45)),
              ),
              child: Text(
                keyLabel(keys[i]),
                style: TextStyle(color: large ? Neu.text : color, fontSize: large ? 15 : 12, height: 1.2),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ── 编辑快捷键 ───────────────────────────────────────────────────────────────

/// 打开编辑页。返回改好的列表（没改 = null）
Future<List<PcShortcut>?> showPcShortcutEditor(BuildContext context, RemoteApi? api, List<PcShortcut> list) {
  return showModalBottomSheet<List<PcShortcut>>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Neu.p.sheet,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
    builder: (_) => _PcShortcutEditor(api: api, initial: list),
  );
}

class _PcShortcutEditor extends StatefulWidget {
  const _PcShortcutEditor({required this.api, required this.initial});

  final RemoteApi? api;
  final List<PcShortcut> initial;

  @override
  State<_PcShortcutEditor> createState() => _PcShortcutEditorState();
}

class _PcShortcutEditorState extends State<_PcShortcutEditor> {
  late final _list = [for (final s in widget.initial) s.copy()];
  bool _changed = false;

  void _change(VoidCallback edit) {
    setState(edit);
    _changed = true;
    PcShortcutStore.save(widget.api, _list);
  }

  Future<void> _edit([int? index]) async {
    final r = await showDialog<_EditResult>(
      context: context,
      useRootNavigator: false, // 弹在 App 自己里面（模拟器里不跑到手机框外面）
      builder: (_) => PcShortcutDialog(initial: index == null ? null : _list[index], api: widget.api),
    );
    if (r == null || !mounted) return;
    _change(() {
      if (r.delete) {
        if (index != null) _list.removeAt(index);
      } else if (index == null) {
        _list.add(r.shortcut!);
      } else {
        _list[index] = r.shortcut!;
      }
    });
  }

  Widget _row(int i, Widget grip) {
    final s = _list[i];
    final row = Row(
      children: [
        grip, // 按住 ≡ 上下拖（放左边，右边一列全是开关，上下对齐）
        Expanded(
          child: GestureDetector(
            key: ValueKey('pcs-row-$i'),
            behavior: HitTestBehavior.opaque,
            onTap: () => _edit(i),
            child: Row(
              children: [
                Icon(s.iconData, size: 22, color: s.on ? Neu.text : Neu.faint),
                const SizedBox(width: 12),
                // 上面名字、下面按键；名字太长才截掉，按键一整行，看得全
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 5,
                    children: [
                      Text(
                        s.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: s.on ? Neu.text : Neu.sub, fontSize: 15, fontWeight: FontWeight.w500),
                      ),
                      if (s.op != null)
                        Text(
                          s.combo,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: s.on ? Neu.sub : Neu.faint, fontSize: 12),
                        )
                      else
                        KeyLabels(s.keys, dim: !s.on),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(right: 14),
          child: NeuToggle(key: ValueKey('pcs-toggle-$i'), value: s.on, onChanged: (v) => _change(() => s.on = v)),
        ),
      ],
    );
    // 往左滑删除
    return Dismissible(
      key: ObjectKey(s),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        color: Neu.red,
        child: const Text(
          '删除',
          style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ),
      onDismissed: (_) {
        Sfx.press();
        _change(() => _list.remove(s));
      },
      child: row,
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: media.size.height * 0.88),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(
              title: '快捷键',
              hint: '按住 ≡ 拖动排序，点一行修改，左滑删除',
              doneKey: const ValueKey('pcs-done'),
              onDone: () => Navigator.pop(context, _changed ? _list : null),
            ),
            Flexible(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: DragReorderList(
                  count: _list.length,
                  rowHeight: 68,
                  itemKey: (i) => _list[i],
                  itemBuilder: (_, i, grip) => _row(i, grip),
                  onReorder: (from, to) => _change(() => _list.insert(to, _list.removeAt(from))),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              child: Row(
                spacing: 10,
                children: [
                  Expanded(
                    child: FlatButton(
                      key: const ValueKey('pcs-add'),
                      primary: true,
                      onTap: () => _edit(),
                      child: const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        spacing: 6,
                        children: [LIcon(LineIcon.plus, size: 18, weight: 2.2), Text('添加快捷键')],
                      ),
                    ),
                  ),
                  FlatButton(
                    key: const ValueKey('pcs-reset'),
                    onTap: () => _change(() {
                      _list
                        ..clear()
                        ..addAll(PcShortcutStore.defaults());
                    }),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 6,
                      children: [LIcon(LineIcon.reset, size: 18), Text('恢复默认')],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── 添加 / 修改一个快捷键 ─────────────────────────────────────────────────────

class _EditResult {
  const _EditResult(this.shortcut) : delete = false;
  const _EditResult.delete() : shortcut = null, delete = true;

  final PcShortcut? shortcut;
  final bool delete;
}

/// 再按的键：分组（整个键盘上的键都在；电脑端 InputInjector.KeyNames 要认得每一个，测试里会对一遍）
final pcKeyGroups = <(String, List<String>)>[
  ('字母', 'abcdefghijklmnopqrstuvwxyz'.split('')),
  ('数字', '1234567890'.split('')),
  ('符号', ['+', '-', '=', '[', ']', '\\', ';', "'", ',', '.', '/', '`']),
  ('F 键', [for (var i = 1; i <= 24; i++) 'f$i']),
  ('方向', 'up down left right home end pageup pagedown'.split(' ')),
  (
    '功能',
    'esc tab enter space backspace delete insert prtsc capslock scrolllock pause menu rctrl ralt rshift rwin'.split(
      ' ',
    ),
  ),
  (
    '小键盘',
    'num7 num8 num9 numdiv nummul numsub num4 num5 num6 numadd numenter numdot num1 num2 num3 num0 numlock'.split(' '),
  ),
  (
    '多媒体',
    'volmute voldown volup mediaprev mediaplay medianext mediastop browserback browserforward browserrefresh '
            'browserhome browsersearch browserfav mail calc'
        .split(' '),
  ),
];

/// 添加 / 修改：最上面选"组合键"还是"电脑操作"。
/// 组合键：名字、按住的键（可多选）、再按的键（分组点选）、图标（点进去整页选）；接了实体键盘也可以直接按组合键。
/// 电脑操作：按分类点一个（电源、打开程序、剪贴板和截图、声音和播放），名字和图标自动填上，也能改
class PcShortcutDialog extends StatefulWidget {
  const PcShortcutDialog({super.key, this.initial, this.api});

  final PcShortcut? initial;

  /// 列"打开程序"用（电脑上配置的程序）
  final RemoteApi? api;

  @override
  State<PcShortcutDialog> createState() => _PcShortcutDialogState();
}

class _PcShortcutDialogState extends State<PcShortcutDialog> {
  late final Set<String> _mods = {...?widget.initial?.keys.where(modifierKeys.contains)};
  late String? _main = widget.initial?.keys.where((k) => !modifierKeys.contains(k)).firstOrNull;
  late String _icon = widget.initial?.icon ?? 'star';
  late final _name = TextEditingController(text: widget.initial?.name ?? '');
  late int _group = _groupOf(_main);
  bool _tried = false; // 没选"再按的键"（或者电脑操作）就点了保存：提示变红

  late bool _isOp = widget.initial?.op != null;
  late String? _op = widget.initial?.op;
  late int _opGroup = _op == null ? 0 : max(0, pcOpGroups.indexOf(pcOpGroup(_op!)));
  late bool _nameTouched = widget.initial != null; // 自己改过名字：选别的操作时不覆盖
  late bool _iconTouched = widget.initial != null;
  late int _delay = widget.initial?.powerDelay ?? 5; // 关机 / 重启的倒计时秒数
  List<String>? _apps; // 电脑上配置的程序（读到之前是 null）

  List<String> get _keys => [...modifierKeys.where(_mods.contains), ?_main];

  static int _groupOf(String? k) {
    if (k == null) return 0;
    final i = pcKeyGroups.indexWhere((g) => g.$2.contains(k));
    return i < 0 ? 0 : i;
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onHardware);
    _name.addListener(() {
      if (_name.text != _autoName) _nameTouched = true;
    });
    widget.api?.apps().then(
      (l) {
        if (mounted) setState(() => _apps = l);
      },
      onError: (_) {
        if (mounted) setState(() => _apps = const []);
      },
    );
  }

  String _autoName = '';

  /// 加程序 / 删程序（和主页"管理程序"同一页）；新加的那个直接选上
  Future<void> _manageApps() async {
    final api = widget.api;
    if (api == null) return;
    Sfx.press();
    String? added;
    await showManageApps(
      context,
      api: api,
      apps: _apps ?? const [],
      onAdded: (name) => setState(() {
        _apps = [...?_apps, if (!(_apps?.contains(name) ?? false)) name];
        added = name;
      }),
      onRemoved: (name) => setState(() {
        _apps = [...?_apps]..remove(name);
        if (_op == pcAppOp(name)) _op = null;
      }),
    );
    if (added != null && mounted && (_apps?.contains(added) ?? false)) _pickOp(pcAppOp(added!));
  }

  void _pickOp(String id) {
    setState(() {
      _op = id;
      final o = pcOpFor(id)!;
      if (!_nameTouched || _name.text.trim().isEmpty) {
        _autoName = o.label;
        _name.text = o.label;
        _nameTouched = false;
      }
      if (!_iconTouched) _icon = o.icon;
    });
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardware);
    _name.dispose();
    super.dispose();
  }

  /// 实体键盘：按住修饰键再按一个键 = 直接录进来（不按修饰键打字是在填名字，不抢）
  bool _onHardware(KeyEvent e) {
    if (e is! KeyDownEvent || _isOp) return false;
    final k = hardwareKeyName(e.logicalKey);
    if (k == null) return false;
    final hw = HardwareKeyboard.instance;
    final mods = {
      if (hw.isControlPressed) 'ctrl',
      if (hw.isAltPressed) 'alt',
      if (hw.isShiftPressed) 'shift',
      if (hw.isMetaPressed) 'win',
    };
    if (mods.isEmpty) return false;
    setState(() {
      _mods
        ..clear()
        ..addAll(mods);
      _main = k;
      _group = _groupOf(k);
    });
    return true;
  }

  Future<void> _pickIcon() async {
    final r = await Navigator.of(context)
        .push<String>(MaterialPageRoute(fullscreenDialog: false, builder: (_) => PcIconPickerPage(selected: _icon)));
    if (r != null && mounted) {
      setState(() {
        _icon = r;
        _iconTouched = true;
      });
    }
  }

  void _save() {
    final keys = _keys;
    final name = _name.text.trim();
    if (_isOp) {
      final op = _op;
      if (op == null) {
        setState(() => _tried = true);
        return;
      }
      Navigator.pop(
        context,
        _EditResult(
          PcShortcut.op(
            op,
            name: name.isEmpty ? null : name,
            icon: _icon,
            on: widget.initial?.on ?? true,
            delay: isPowerOp(op) ? _delay : null,
          ),
        ),
      );
      return;
    }
    if (_main == null) {
      setState(() => _tried = true);
      return;
    }
    Navigator.pop(
      context,
      _EditResult(
        PcShortcut(name.isEmpty ? keys.map(keyLabel).join(' + ') : name, keys, _icon, on: widget.initial?.on ?? true),
      ),
    );
  }

  Widget _section(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 16, 0, 8),
    child: Text(
      text,
      style: TextStyle(color: Neu.sub, fontSize: 12.5, fontWeight: FontWeight.w600, letterSpacing: 0.6),
    ),
  );

  Widget _grid(List<Widget> children, {int cols = 6, double gap = 6}) => LayoutBuilder(
    builder: (context, box) {
      final w = (box.maxWidth - gap * (cols - 1)) / cols;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [for (final c in children) SizedBox(width: w, child: c)],
      );
    },
  );

  List<Widget> _keyPicker(List<String> keys, List<String> groupKeys) => [
    _section('按住的键（可以多选）'),
    Row(
      spacing: 8,
      children: [
        for (final k in modifierKeys)
          Expanded(
            child: _Pick(
              key: ValueKey('pcs-mod-$k'),
              label: keyLabel(k),
              selected: _mods.contains(k),
              height: 42,
              onTap: () => setState(() => _mods.contains(k) ? _mods.remove(k) : _mods.add(k)),
            ),
          ),
      ],
    ),
    _section('再按的键'),
    _grid(cols: 4, [
      for (final (i, (title, _)) in pcKeyGroups.indexed)
        _Pick(
          key: ValueKey('pcs-group-$i'),
          label: title,
          selected: i == _group,
          height: 34,
          onTap: () => setState(() => _group = i),
        ),
    ]),
    const SizedBox(height: 12),
    _grid([
      for (final k in groupKeys)
        _Pick(
          key: ValueKey('pcs-key-$k'),
          label: keyLabel(k),
          selected: _main == k,
          onTap: () => setState(() => _main = _main == k ? null : k),
        ),
    ]),
    const SizedBox(height: 14),
    // 会发送：Alt + F4
    Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text('会发送：', style: TextStyle(color: Neu.sub, fontSize: 13.5)),
        Expanded(
          child: _main == null
              ? Text('还没选"再按的键"', style: TextStyle(color: _tried ? Neu.red : Neu.faint, fontSize: 13.5))
              : KeyLabels(keys, key: const ValueKey('pcs-preview'), large: true),
        ),
      ],
    ),
  ];

  List<Widget> _opPicker() {
    final group = pcOpGroups[_opGroup];
    final ops = group == '打开程序'
        ? [for (final a in _apps ?? const <String>[]) pcOpFor(pcAppOp(a))!]
        : [
            for (final o in pcOps)
              if (o.group == group) o,
          ];
    return [
      _section('选一个操作'),
      Row(
        spacing: 6,
        children: [
          for (final (i, title) in pcOpGroups.indexed)
            Expanded(
              child: _Pick(
                key: ValueKey('pcs-opgroup-$i'),
                label: title,
                selected: i == _opGroup,
                height: 34,
                onTap: () => setState(() => _opGroup = i),
              ),
            ),
        ],
      ),
      const SizedBox(height: 8),
      if (group == '打开程序' && _apps == null)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Text('正在读电脑上的程序…', style: TextStyle(color: Neu.faint, fontSize: 13)),
        )
      else
        _grid([
          for (final o in ops)
            _Pick(key: ValueKey('pcs-op-${o.id}'), label: o.label, selected: _op == o.id, onTap: () => _pickOp(o.id)),
          // 列表里没有想要的：从电脑装的程序里挑，或者自己填路径
          if (group == '打开程序' && widget.api != null)
            _Pick(key: const ValueKey('pcs-add-app'), label: '＋ 添加程序…', selected: false, onTap: _manageApps),
        ], cols: 2),
      if (_op == null && _tried)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text('还没选操作', style: TextStyle(color: Neu.red, fontSize: 13.5)),
        ),
      // 关机 / 重启：倒计时秒数，直接填（0 = 马上关）
      if (isPowerOp(_op)) ...[
        const SizedBox(height: 14),
        Container(
          height: 52,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: sheetCardFill,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: sheetCardBorder),
          ),
          child: Row(
            children: [
              Text('倒计时', style: TextStyle(color: Neu.text, fontSize: 15)),
              const Spacer(),
              PowerDelayField(
                key: const ValueKey('pcs-delay'),
                seconds: _delay,
                color: Neu.text,
                fill: Neu.p.inset,
                onChanged: (v) => _delay = v,
              ),
            ],
          ),
        ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final keys = _keys;
    final (_, groupKeys) = pcKeyGroups[_group];
    return Dialog(
      backgroundColor: Neu.p.dialog,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.initial == null ? '添加快捷键' : '修改快捷键',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: Neu.text, letterSpacing: 0.5),
              ),
              const SizedBox(height: 14),
              Row(
                spacing: 8,
                children: [
                  for (final (op, label) in [(false, '组合键'), (true, '电脑操作')])
                    Expanded(
                      child: _Pick(
                        key: ValueKey('pcs-kind-${op ? 'op' : 'keys'}'),
                        label: label,
                        selected: _isOp == op,
                        height: 38,
                        onTap: () => setState(() {
                          _isOp = op;
                          _tried = false;
                        }),
                      ),
                    ),
                ],
              ),
              _section('名字'),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: Neu.p.inset,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: sheetCardBorder),
                ),
                child: TextField(
                  key: const ValueKey('pcs-name'),
                  controller: _name,
                  style: TextStyle(color: Neu.text, fontSize: 15),
                  decoration: InputDecoration(
                    border: InputBorder.none,
                    hintText: _isOp ? '不填就用操作的名字' : '不填就用按键当名字',
                    hintStyle: TextStyle(color: Neu.faint),
                  ),
                ),
              ),
              if (_isOp) ..._opPicker() else ..._keyPicker(keys, groupKeys),
              const SizedBox(height: 14),
              // 图标：只占一行，点进去整页选
              GestureDetector(
                key: const ValueKey('pcs-icon-row'),
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  Sfx.press();
                  _pickIcon();
                },
                child: Container(
                  height: 52,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    color: sheetCardFill,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: sheetCardBorder),
                  ),
                  child: Row(
                    children: [
                      Text('图标', style: TextStyle(color: Neu.text, fontSize: 15)),
                      const Spacer(),
                      Icon(pcShortcutIcon(_icon), size: 22, color: Neu.text),
                      const SizedBox(width: 8),
                      Icon(Icons.chevron_right, size: 20, color: Neu.faint),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 22),
              Row(
                spacing: 10,
                children: [
                  if (widget.initial != null)
                    FlatButton(
                      key: const ValueKey('pcs-delete'),
                      onTap: () => Navigator.pop(context, const _EditResult.delete()),
                      child: Text('删除', style: TextStyle(color: Neu.red)),
                    ),
                  Expanded(
                    child: FlatButton(onTap: () => Navigator.pop(context), child: const Text('取消')),
                  ),
                  Expanded(
                    child: FlatButton(
                      key: const ValueKey('pcs-save'),
                      primary: true,
                      onTap: _save,
                      child: const Text('保存'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 选择键：扁平小方块，选中 = 实心反色（和键盘栏的录入窗口一样）
class _Pick extends StatelessWidget {
  const _Pick({super.key, required this.label, required this.selected, required this.onTap, this.height = 38});

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final double height;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? Neu.bg : Neu.text;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        Sfx.press();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: height,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? Neu.text : sheetCardFill,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? Neu.text : sheetCardBorder),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              label,
              style: TextStyle(
                color: fg,
                fontSize: 13.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                letterSpacing: 0.2,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── 选图标（整页，从右边滑进来） ───────────────────────────────────────────────

class PcIconPickerPage extends StatelessWidget {
  const PcIconPickerPage({super.key, required this.selected});

  final String selected;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Neu.p.sheet,
      // 按手机的宽度排：电脑窗口、iPad 上也是中间一列，一行 4 个
      body: SafeArea(
        child: MaxWidth(
          width: 460,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 6, 16, 6),
                child: Row(
                  children: [
                    IconButton(
                      key: const ValueKey('pcs-icon-back'),
                      icon: Icon(Icons.arrow_back_ios_new, size: 20, color: Neu.text),
                      tooltip: '返回',
                      onPressed: () => Navigator.pop(context),
                    ),
                    Text(
                      '选择图标',
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: Neu.text, letterSpacing: 0.5),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
                  children: [
                    for (final (group, icons) in pcShortcutIconGroups) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(2, 14, 0, 10),
                        child: Text(
                          group,
                          style: TextStyle(color: Neu.sub, fontSize: 12.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                      LayoutBuilder(
                        builder: (context, box) {
                          // 每组都是 4 的倍数：一行 4 个，行行排满
                          const cols = 4, gap = 10.0;
                          final w = (box.maxWidth - gap * (cols - 1)) / cols;
                          return Wrap(
                            spacing: gap,
                            runSpacing: gap,
                            children: [
                              for (final (id, icon) in icons)
                                GestureDetector(
                                  key: ValueKey('pcs-icon-$id'),
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () {
                                    Sfx.press();
                                    Navigator.pop(context, id);
                                  },
                                  child: Container(
                                    width: w,
                                    height: 52,
                                    decoration: BoxDecoration(
                                      color: id == selected ? Neu.text : sheetCardFill,
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(color: id == selected ? Neu.text : sheetCardBorder),
                                    ),
                                    child: Icon(icon, size: 24, color: id == selected ? Neu.bg : Neu.text),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
