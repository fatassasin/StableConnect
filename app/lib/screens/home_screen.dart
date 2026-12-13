import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../app_mode.dart';
import '../layout/home_layout.dart';
import '../layout/layout_editor_screen.dart';
import '../live/live_prefs.dart';
import '../photo_sync.dart';
import '../live/live_settings_sheet.dart';
import '../settings.dart';
import '../share_bridge.dart';
import '../update.dart';
import 'live_screen.dart';
import 'photos_screen.dart';
import 'screenshot_screen.dart';
import 'settings_screen.dart';

/// 主界面：电脑状态 + 一组组按钮（电源、声音、剪贴板、打开程序……）。
/// 有哪些按钮、怎么排由"主页布局"决定（见 layout/home_layout.dart），右上角可以编辑。
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  ConnectionSettings? _settings;
  RemoteApi? _api;
  PcStatus? _status;
  String? _statusError;
  List<String> _apps = const [];
  HomeLayout _layout = HomeLayout.defaults;
  Timer? _timer;
  UpdateInfo? _update;
  int _laterBuild = 0; // 点了"以后再说"的那一版，这次打开 App 期间不再提示
  DateTime _lastUpdateCheck = DateTime(2000);
  bool _resumeChecked = false;

  /// "电脑发来的照片视频自动存进相册"（存在手机上，默认开）
  final _autoSave = ValueNotifier<bool>(true);
  bool _autoBusy = false;
  String? _autoProblem; // 同一个问题只提示一次

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
    _loadAutoSave();
  }

  Future<void> _loadAutoSave() async {
    _autoSave.value = await SettingsStore.loadAutoSave();
    _autoSave.addListener(() {
      unawaited(SettingsStore.saveAutoSave(_autoSave.value));
      _autoProblem = null;
      _autoReceive();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _autoSave.dispose();
    super.dispose();
  }

  // App 切到后台就停掉自动刷新，回到前台立刻刷新一次
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _startPolling();
      _syncNewPhotos();
      _checkUpdate();
    } else if (state == AppLifecycleState.paused) {
      _timer?.cancel();
    }
  }

  Future<void> _init() async {
    final s = await SettingsStore.load();
    if (!mounted) return;
    if (!s.isComplete) {
      final saved = await Navigator.of(context)
          .push<ConnectionSettings>(MaterialPageRoute(builder: (_) => SettingsScreen(initial: s, firstRun: true)));
      _apply(saved ?? s);
    } else {
      _apply(s);
    }
  }

  void _apply(ConnectionSettings s) {
    setState(() {
      _settings = s;
      _api = s.isComplete ? s.toApi() : null;
      _status = null;
      _statusError = null;
      _apps = const [];
    });
    unawaited(ShareBridge.saveConnection(s)); // 共享菜单里的 Reach 也用这份连接设置
    _startPolling();
    _loadApps();
    _loadLayout();
    _checkUpdate(force: true);
    _maybeResumeLive();
    _maybeOpenEditor();
    _syncNewPhotos();
  }

  /// 打开 App（或切回来）时把新拍的照片传到电脑（设置里打开了才传）
  Future<void> _syncNewPhotos() async {
    final api = _api;
    if (api == null || !PhotoSync.supported || AppMode.onServerPc) return;
    final (count, problem) = await PhotoSync().run(api);
    if (!mounted || (count == 0 && problem == null)) return;
    _toast(
      problem == null
          ? '新拍的 $count 个已传到电脑'
          : count == 0
          ? '新照片没传到电脑：$problem'
          : '新拍的传了 $count 个，剩下的下次打开再传：$problem',
      error: problem != null,
    );
  }

  /// 从托盘图标打开界面编辑器：布局读好后直接进"编辑主页"
  Future<void> _maybeOpenEditor() async {
    if (_api == null || !AppMode.takeOpenEditor()) return;
    await _loadLayout();
    if (mounted) await _editLayout();
  }

  /// 上次关 App 时停在实时画面（而且设置里开着"记住实时画面"）：直接进去
  Future<void> _maybeResumeLive() async {
    if (_resumeChecked) return;
    _resumeChecked = true;
    final api = _api;
    if (api == null || AppMode.onServerPc || !await LivePrefs.wasLive()) return;
    final prefs = await LivePrefs.load();
    if (!prefs.resumeLive || !mounted || api != _api) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => LiveScreen(api: api)));
  }

  /// 不连画面，直接改实时画面的设置（编辑主页里进来）
  Future<void> _editLiveSettings(BuildContext context) async {
    final api = _api;
    if (api == null) return;
    final prefs = await LivePrefs.load(api: api);
    StreamInfo? info;
    try {
      info = await api.streamInfo();
    } catch (_) {
      info = null;
    }
    if (!context.mounted) return;
    final mq = MediaQuery.of(context);
    final physical = mq.size * mq.devicePixelRatio;
    await showLiveSettings(
      context,
      prefs: prefs,
      phone: Resolution(physical.width.round(), physical.height.round()),
      phoneIsPortrait: mq.size.height >= mq.size.width,
      virtualAvailable: info?.virtualDisplay ?? true,
      info: info,
      onChanged: ({bool reconnect = false}) => prefs.save(api: api),
    );
  }

  /// 问电脑有没有备好新版本（自己编译的开发版不问）
  Future<void> _checkUpdate({bool force = false}) async {
    final api = _api;
    if (api == null || appBuild == 0) return;
    if (!force && DateTime.now().difference(_lastUpdateCheck) < const Duration(minutes: 1)) return;
    _lastUpdateCheck = DateTime.now();
    try {
      final info = await api.update();
      if (mounted && api == _api) setState(() => _update = info);
    } on ApiException {
      // 连不上就算了，下次再问
    }
  }

  Future<void> _installUpdate(UpdateInfo info) async {
    // AltStore 只肯从 https 下载（iOS 的规定）；电脑还没准备好 https 时，打开 AltStore 也只会报错
    if (info.url != null && !info.url!.startsWith('https://')) {
      _toast(info.problem ?? '电脑上的 https 下载还没准备好，AltStore 没法下载', error: true);
      return;
    }
    bool opened = false;
    try {
      opened = await launchUrl(info.altStoreUri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
    if (!opened && mounted) {
      await Clipboard.setData(ClipboardData(text: info.url ?? ''));
      _toast('没能打开 AltStore。下载地址已复制，可以粘贴到 Safari 里下载后用 AltStore 打开', error: true);
    }
  }

  void _startPolling() {
    _timer?.cancel();
    if (_api == null) return;
    _refreshStatus();
    _autoReceive();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      _refreshStatus();
      _autoReceive();
      _checkUpdate(); // 开着主页时每分钟问一次有没有新版（不用切出去再回来）
    });
  }

  /// 自动存：App 开着（在前台）时，电脑发来的照片视频直接存进相册。
  /// iPhone 不让 App 在后台一直运行，所以切到后台或关掉时存不了，下次打开再存。
  /// 电脑上的界面编辑器里不做（不然会把要发给手机的文件抢走）
  Future<void> _autoReceive() async {
    final api = _api;
    if (api == null || !_autoSave.value || _autoBusy || AppMode.onServerPc) return;
    _autoBusy = true;
    try {
      final (count, problem) = await PcReceiver(api).receiveAllMedia();
      if (!mounted || api != _api) return;
      if (count > 0) {
        _autoProblem = null;
        _toast(problem == null ? '电脑发来的 $count 个已存进相册' : '存进相册 $count 个，剩下的没存：$problem', error: problem != null);
      } else if (problem != null && problem != _autoProblem) {
        _autoProblem = problem;
        _toast('自动存相册没成功：$problem', error: true);
      }
    } on ApiException {
      // 连不上电脑：状态卡片会提示，这里不重复说
    } finally {
      _autoBusy = false;
    }
  }

  Future<void> _refreshStatus() async {
    final api = _api;
    if (api == null) return;
    try {
      final s = await api.status();
      if (mounted && api == _api) {
        setState(() {
          _status = s;
          _statusError = null;
        });
      }
    } on ApiException catch (e) {
      if (mounted && api == _api) setState(() => _statusError = e.message);
    }
  }

  Future<void> _loadApps() async {
    final api = _api;
    if (api == null) return;
    try {
      final apps = await api.apps();
      if (mounted && api == _api) setState(() => _apps = apps);
    } on ApiException {
      // 状态卡片会显示连接错误，这里不重复提示
    }
  }

  /// 先用上次缓存的布局，再去电脑上拿最新的
  Future<void> _loadLayout() async {
    try {
      final cached = await SettingsStore.loadLayout();
      final parsed = cached == null ? null : HomeLayout.fromJson(jsonDecode(cached));
      if (parsed != null && mounted) setState(() => _layout = parsed);
    } catch (_) {
      // 缓存坏了就当没有
    }
    final api = _api;
    if (api == null) return;
    try {
      final json = await api.layout();
      final fresh = HomeLayout.fromJson(json) ?? HomeLayout.defaults;
      if (mounted && api == _api) setState(() => _layout = fresh);
      await _cacheLayout(json == null ? null : fresh);
    } on ApiException {
      // 连不上就先用缓存的
    }
  }

  static Future<void> _cacheLayout(HomeLayout? layout) async {
    try {
      await SettingsStore.saveLayout(layout == null ? null : jsonEncode(layout.toJson()));
    } catch (_) {
      // 缓存只是为了打开快一点，存不下也没关系
    }
  }

  Future<void> _editLayout() async {
    final api = _api;
    if (api == null) return;
    await _loadApps();
    if (!mounted) return;
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => LayoutEditorScreen(
          initial: _layout,
          apps: _apps,
          onLiveSettings: () => _editLiveSettings(context),
          onSave: (layout) async {
            final msg = await api.saveLayout(layout?.toJson());
            if (!mounted) return;
            setState(() => _layout = layout ?? HomeLayout.defaults);
            await _cacheLayout(layout);
            _toast(msg);
          },
        ),
      ),
    );
  }

  /// 按下一个按钮
  Future<void> _perform(ActionDef def) async {
    final api = _api;
    if (api == null) return;
    if (def.id.startsWith(appPrefix)) {
      final name = def.id.substring(appPrefix.length);
      return _run((a) => a.launchApp(name));
    }
    switch (def.id) {
      case 'lock':
        return _run((a) => a.lock());
      case 'monitor-off':
        return _run((a) => a.monitorOff());
      case 'sleep':
        if (await _confirm('让电脑睡眠？', '睡眠后要在电脑上按键或按电源键唤醒，手机无法再连上它。', '睡眠')) {
          await _run((a) => a.sleep());
        }
      case 'shutdown':
        if (await _confirm('60 秒后关机？', '在倒计时结束前可以点“取消关机”。', '关机')) {
          await _run((a) => a.shutdown(delaySeconds: 60));
        }
      case 'shutdown-cancel':
        return _run((a) => a.cancelShutdown());
      case 'vol-down':
        return _run((a) => a.key('down', times: 2), quiet: true);
      case 'vol-up':
        return _run((a) => a.key('up', times: 2), quiet: true);
      case 'mute':
        return _run((a) => a.key('mute'), quiet: true);
      case 'prev':
        return _run((a) => a.key('prev'), quiet: true);
      case 'playpause':
        return _run((a) => a.key('playpause'), quiet: true);
      case 'next':
        return _run((a) => a.key('next'), quiet: true);
      case 'clip-send':
        return _sendClipboard();
      case 'clip-fetch':
        return _fetchClipboard();
      case 'live':
        return _openLive();
      case 'photo-up':
        final result = await sendPhotosToPc(context, api);
        if (result != null && mounted) _toast(result, error: !result.startsWith('已传'));
      case 'photo-down':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => ReceiveScreen(api: api, autoSave: AppMode.onServerPc ? null : _autoSave),
          ),
        );
      case 'screenshot':
        await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ScreenshotScreen(api: api)));
    }
  }

  /// 实时画面。在被遥控的电脑上（界面编辑器）只看界面、不传画面（黑屏），免得自己看自己无限套娃
  Future<void> _openLive() async {
    final api = _api;
    if (api == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => LiveScreen(api: api, preview: AppMode.onServerPc),
      ),
    );
  }

  Future<void> _openSettings() async {
    final current = _settings ?? ConnectionSettings.defaults;
    final saved = await Navigator.of(context)
        .push<ConnectionSettings>(MaterialPageRoute(builder: (_) => SettingsScreen(initial: current)));
    if (saved != null) _apply(saved);
  }

  void _toast(String text, {bool error = false}) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: error ? Theme.of(context).colorScheme.error : null,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  /// 执行一个操作：轻震动 → 调接口 → 弹出结果
  Future<void> _run(Future<String> Function(RemoteApi api) action, {bool quiet = false}) async {
    final api = _api;
    if (api == null) return;
    HapticFeedback.lightImpact();
    try {
      final msg = await action(api);
      if (!quiet && mounted) _toast(msg);
    } on ApiException catch (e) {
      if (mounted) _toast(e.message, error: true);
    }
  }

  Future<bool> _confirm(String title, String body, String ok) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ok)),
        ],
      ),
    );
    return result ?? false;
  }

  Future<void> _sendClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (text.isEmpty) {
      if (mounted) _toast('手机剪贴板里没有文字', error: true);
      return;
    }
    await _run((api) => api.setClipboard(text));
  }

  Future<void> _fetchClipboard() async {
    final api = _api;
    if (api == null) return;
    HapticFeedback.lightImpact();
    try {
      final text = await api.getClipboard();
      if (text.isEmpty) {
        if (mounted) _toast('电脑剪贴板里没有文字');
        return;
      }
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) {
        final preview = text.length > 40 ? '${text.substring(0, 40)}…' : text;
        _toast('已复制到手机：$preview');
      }
    } on ApiException catch (e) {
      if (mounted) _toast(e.message, error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = _api;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Reach'),
        actions: [
          if (api != null)
            IconButton(icon: const Icon(Icons.dashboard_customize_outlined), onPressed: _editLayout, tooltip: '编辑主页'),
          IconButton(icon: const Icon(Icons.settings), onPressed: _openSettings, tooltip: '连接设置'),
        ],
      ),
      body: api == null
          ? Center(
              child: FilledButton(onPressed: _openSettings, child: const Text('设置连接')),
            )
          : RefreshIndicator(
              onRefresh: () async {
                await Future.wait([_refreshStatus(), _loadApps(), _loadLayout(), _checkUpdate(force: true)]);
              },
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                children: [
                  if (_update case final u? when u.isNewerThan(appBuild) && u.build != _laterBuild) ...[
                    UpdateBanner(
                      info: u,
                      onUpdate: () => _installUpdate(u),
                      onLater: () => setState(() => _laterBuild = u.build),
                    ),
                    const SizedBox(height: 8),
                  ],
                  _LiveCard(status: _status, error: _statusError, onTap: _openLive),
                  for (final (title, buttons) in resolveLayout(_layout, _apps)) ...[
                    const SizedBox(height: 16),
                    _Section(
                      title: title,
                      children: [
                        for (final b in buttons)
                          _ActionTile(
                            icon: b.icon,
                            label: b.label,
                            onTap: () => _perform(b.def),
                            onLongPress: _editLayout,
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
    );
  }
}

/// 主页最上面：大大的"实时画面"按钮，顺便显示电脑连没连上
class _LiveCard extends StatelessWidget {
  const _LiveCard({required this.status, required this.error, required this.onTap});

  final PcStatus? status;
  final String? error;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final s = status;
    final online = error == null && s != null;
    return Card(
      key: const ValueKey('live-card'),
      color: scheme.primaryContainer,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 20, 12, 20),
          child: Row(
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(16)),
                child: Icon(Icons.live_tv, color: scheme.onPrimary, size: 30),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('实时画面', style: text.titleLarge?.copyWith(color: scheme.onPrimaryContainer)),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: online ? Colors.green : (error != null ? scheme.error : scheme.outline),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            online ? '${s.host} 已连接' : (error ?? '正在连接电脑…'),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodyMedium?.copyWith(
                              color: error != null ? scheme.error : scheme.onPrimaryContainer.withValues(alpha: 0.8),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: scheme.onPrimaryContainer),
            ],
          ),
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Text(title, style: Theme.of(context).textTheme.titleSmall),
        ),
        GridView.count(
          crossAxisCount: 3,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.15,
          children: children,
        ),
      ],
    );
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({required this.icon, required this.label, required this.onTap, this.onLongPress});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// 长按任意按钮 = 编辑主页
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 28, color: scheme.primary),
              const SizedBox(height: 8),
              Text(label, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis),
            ],
          ),
        ),
      ),
    );
  }
}
