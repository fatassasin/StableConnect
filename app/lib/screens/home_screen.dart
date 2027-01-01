import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../app_mode.dart';
import '../app_settings_sync.dart';
import '../layout/home_layout.dart';
import '../layout/layout_editor_screen.dart';
import '../live/live_prefs.dart';
import '../live/pc_shortcuts.dart' show PcShortcutStore;
import '../live/power_countdown.dart';
import '../photo_sync.dart';
import '../live/live_settings_sheet.dart';
import '../settings.dart';
import '../share_bridge.dart';
import '../update.dart';
import '../ui/adaptive.dart';
import '../ui/mascot.dart';
import '../ui/neu.dart';
import '../ui/reach_icons.dart';
import '../ui/sfx.dart';
import '../ui/toast.dart';
import 'home_tab.dart';
import 'live_screen.dart';
import 'photos_screen.dart';
import 'screen_tab.dart';
import 'screenshot_screen.dart';
import 'settings_screen.dart';

/// 主界面：底部四个按钮切换 主页 / 画面 / 照片 / 设置。
/// 主页上有哪些按钮由"主页布局"决定（见 layout/home_layout.dart），长按任意按钮可以编辑。
/// 刚打开时是启动画面；连不上电脑时（设置页除外）显示"暂时连不上电脑"。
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
  double? _updateProgress; // 正在下载新版安装包时的进度 0~1
  int _laterBuild = 0; // 点了"以后再说"的那一版，这次打开 App 期间不再提示
  DateTime _lastUpdateCheck = DateTime(2000);
  bool _resumeChecked = false;

  /// 底部四个按钮：0 主页、1 画面、2 照片、3 设置
  int _tab = 0;

  /// 启动画面：第一次问到电脑状态（或超时）前显示
  bool _splash = true;

  /// "电脑发来的照片视频自动存进相册"（存在手机上，默认开）
  final _autoSave = ValueNotifier<bool>(true);
  bool _autoBusy = false;
  String? _autoProblem; // 同一个问题只提示一次
  String? _gotClip; // 已经放进手机剪贴板的那一段（电脑还没来得及去掉时不再收一次）
  bool _clipBusy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Sfx.init();
    Mascot.load();
    _init();
    _loadAutoSave();
    // 电脑一直不回话：最多等 6 秒就收起启动画面
    Timer(const Duration(seconds: 6), _endSplash);
  }

  void _endSplash() {
    if (mounted && _splash) setState(() => _splash = false);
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
      _pullShared();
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
      if (!s.isComplete) _splash = false;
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
    _pullShared();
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

  /// 在家更新：把网址交给 AltStore，它自己从电脑下载、安装（AltStore 只肯从 https 下载）
  Future<void> _installWithAltStore(UpdateInfo info) async {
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

  /// 在外面更新：先把安装包下载到手机（这时 Tailscale 还开着，连得上电脑），
  /// 再弹出"用其他 App 打开"交给 SideStore。SideStore 安装时要开 WireGuard（连它自己的小代理），
  /// iPhone 同一时间只能开一个 VPN，所以不能像以前 AltStore 那样直接把网址交给它下载
  Future<void> _installUpdate(UpdateInfo info, Rect origin) async {
    if (_updateProgress != null) return;
    setState(() => _updateProgress = 0);
    File? ipa;
    try {
      final dir = Directory('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}updates');
      ipa = await downloadUpdate(
        info,
        dir,
        onProgress: (p) {
          if (mounted && (p - (_updateProgress ?? 0)).abs() >= 0.01) setState(() => _updateProgress = p);
        },
      );
    } catch (e) {
      if (mounted) _toast('安装包没下载下来：$e', error: true);
    }
    if (!mounted) return;
    setState(() => _updateProgress = null);
    if (ipa == null) return;
    if (!await ShareBridge.openInstaller(ipa.path, origin)) {
      if (mounted) _toast('手机上没找到 SideStore。先装好 SideStore，再点"更新"', error: true);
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
        if (problem == null) {
          ReachToast.show(context, '已保存 $count 个到相册', subtitle: '来自电脑 · 刚刚', kind: ToastKind.success);
        } else {
          _toast('存进相册 $count 个，剩下的没存：$problem', error: true);
        }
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
          _splash = false;
        });
        if (s.clip case final id?) unawaited(_receiveClip(api, id));
      }
    } on ApiException catch (e) {
      if (mounted && api == _api) {
        setState(() {
          _statusError = e.message;
          _splash = false;
        });
      }
    }
  }

  /// 电脑上点了"发送剪贴板"：放进这台手机的剪贴板。
  /// 界面编辑器里不做（不然会把要发给手机的抢走）；切到后台时 iPhone 不让写剪贴板，留到回来再收
  Future<void> _receiveClip(RemoteApi api, String id) async {
    bool away() => switch (WidgetsBinding.instance.lifecycleState) {
      AppLifecycleState.paused || AppLifecycleState.hidden || AppLifecycleState.detached => true,
      _ => false,
    };
    if (_clipBusy || AppMode.onServerPc || away()) return;
    _clipBusy = true;
    try {
      if (id != _gotClip) {
        final clip = await api.phoneClip();
        if (clip == null || !mounted || away()) return;
        await Clipboard.setData(ClipboardData(text: clip.text));
        id = _gotClip = clip.id;
        if (mounted) _clipToast(clip.text);
      }
      await api.removePhoneClip(id);
    } on ApiException {
      // 断了：下次问状态时再收
    } finally {
      _clipBusy = false;
    }
  }

  void _clipToast(String text) => _toast('已复制到手机：${text.length > 40 ? '${text.substring(0, 40)}…' : text}');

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
          api: api,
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
    unawaited(_loadApps()); // 编辑时可能加了 / 删了程序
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
        // 倒计时用快捷键里"关机"那个的秒数（在它的修改窗口里填）
        final keys = await PcShortcutStore.load(api);
        final seconds = keys.where((s) => s.op == 'shutdown').firstOrNull?.powerDelay ?? 5;
        if (!mounted) return;
        final err = await runPowerOff(context, api, restart: false, seconds: seconds);
        if (err != null && mounted) _toast(err, error: true);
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
        if (result != null && mounted) {
          final ok = result.startsWith('已传');
          ReachToast.show(context, result, kind: ok ? ToastKind.success : ToastKind.error);
        }
      case 'photo-down':
        _select(2);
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

  void _select(int tab) {
    if (tab != _tab) setState(() => _tab = tab);
    // 打开设置页时取一次共用设置（可能刚在电脑上的界面编辑器里改过）
    if (tab == 3) _pullShared();
  }

  /// 外观、声音和震动在手机和电脑上的界面编辑器之间共用（存在电脑上）
  void _pullShared() {
    final api = _api;
    if (api != null) unawaited(AppSettingsSync.pull(api));
  }

  void _toast(String text, {bool error = false}) =>
      ReachToast.show(context, text, kind: error ? ToastKind.error : ToastKind.info);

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
      if (mounted) _clipToast(text);
    } on ApiException catch (e) {
      if (mounted) _toast(e.message, error: true);
    }
  }

  /// 播放卡片上的媒体键
  Future<void> _mediaKey(String key) =>
      _run((a) => a.key(key, times: key == 'up' || key == 'down' ? 2 : 1), quiet: true);

  Widget _home(RemoteApi api) {
    final sections = resolveLayout(_layout, _apps);
    final items = <MosaicItem>[
      for (final (title, buttons) in sections)
        for (final b in buttons)
          if (!soundActions.contains(b.def.id) && b.def.id != 'live') (button: b, section: title),
    ];
    final hasPlayer = sections.any((s) => s.$2.any((b) => soundActions.contains(b.def.id)));
    final status = _status;
    return RefreshIndicator(
      onRefresh: () async {
        await Future.wait([_refreshStatus(), _loadApps(), _loadLayout(), _checkUpdate(force: true)]);
      },
      child: ListView(
        padding: const EdgeInsets.fromLTRB(22, 12, 22, 24),
        children: [
          Row(
            children: [
              Text('Reach', style: Neu.title),
              const SizedBox(width: 12),
              Expanded(
                child: status == null
                    ? const SizedBox()
                    : Align(
                        alignment: Alignment.centerRight,
                        child: NeuPill(text: status.host),
                      ),
              ),
            ],
          ),
          if (_update case final u? when u.isNewerThan(appBuild) && u.build != _laterBuild) ...[
            const SizedBox(height: 16),
            UpdateBanner(
              info: u,
              progress: _updateProgress,
              onUpdate: (origin) => _installUpdate(u, origin),
              onAltStore: () => _installWithAltStore(u),
              onLater: () => setState(() => _laterBuild = u.build),
            ),
          ],
          ValueListenableBuilder(
            valueListenable: Mascot.enabled,
            builder: (_, on, _) => SizedBox(height: on ? PeekingMascot.overhang(78) + 10 : 20),
          ),
          SizedBox(
            height: 196,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: PeekingMascot(
                    child: LiveCard(api: api, preview: !AppMode.onServerPc, onTap: _openLive, onLongPress: _editLayout),
                  ),
                ),
                if (hasPlayer) ...[
                  const SizedBox(width: ActionMosaic.gap),
                  Expanded(
                    child: PlayerCard(api: api, onKey: _mediaKey, onLongPress: _editLayout),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: ActionMosaic.gap),
          ActionMosaic(
            items: items,
            onTap: (b) => _perform(b.def),
            onLongPress: _editLayout,
            stripBuilder: (m) => OutboxStrip(api: api, item: m, onTap: () => _select(2), onLongPress: _editLayout),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final api = _api;
    final tab = api == null ? 3 : _tab;
    final Widget page;
    if (_splash) {
      page = const _Splash();
    } else if (api != null && _statusError != null && tab != 3) {
      page = _LostView(error: _statusError!, onRetry: _refreshStatus);
    } else {
      page = switch (tab) {
        0 => _home(api!),
        1 => ScreenTab(key: ValueKey(api), api: api, preview: !AppMode.onServerPc, onOpenLive: _openLive),
        2 => ReceiveScreen(
          key: ValueKey(api),
          api: api!,
          autoSave: AppMode.onServerPc ? null : _autoSave,
          embedded: true,
        ),
        _ => SettingsScreen(
          key: ValueKey(_settings),
          initial: _settings ?? ConnectionSettings.defaults,
          onSaved: _apply,
          connectedHost: _statusError == null ? _status?.host : null,
          onEditLayout: api == null ? null : _editLayout,
        ),
      };
    }
    ReachToast.bottomGap = _splash ? 40 : 96;
    return Scaffold(
      backgroundColor: Neu.bg,
      body: NeuPage(
        child: Column(
          children: [
            Expanded(
              child: SafeArea(
                bottom: false,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  child: KeyedSubtree(
                    key: ValueKey(_splash ? 'splash' : (page is _LostView ? 'lost' : 'tab$tab')),
                    // 宽屏上主页、画面、设置限定宽度居中；照片页铺满（宽了能多放几列）
                    child: tab == 2 && !_splash ? page : _BottomFade(child: MaxWidth(child: page)),
                  ),
                ),
              ),
            ),
            if (!_splash)
              MaxWidth(
                child: _Dock(tab: tab, onSelect: api == null ? (_) {} : _select),
              ),
          ],
        ),
      ),
    );
  }
}

/// 页面内容在底栏上方慢慢淡出，而不是被一刀切断（窗口矮、内容没显示完时，
/// 下一排按钮露出来的一截和它的光影会在切口处形成一条硬边，浅色时特别明显）
class _BottomFade extends StatelessWidget {
  const _BottomFade({required this.child});

  final Widget child;

  static const _height = 28.0;

  @override
  Widget build(BuildContext context) => ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (r) => LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: const [Colors.black, Colors.black, Colors.transparent],
      stops: [0, r.height <= _height ? 0 : 1 - _height / r.height, 1],
    ).createShader(r),
    child: child,
  );
}

/// 底部四个按钮：当前那一页是按下去的样子
class _Dock extends StatelessWidget {
  const _Dock({required this.tab, required this.onSelect});

  final int tab;
  final ValueChanged<int> onSelect;

  static const _items = [('home', '主页'), ('live', '画面'), ('photos', '照片'), ('tune', '设置')];

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.paddingOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(18, 8, 18, bottom > 0 ? bottom : 14),
      child: Row(
        children: [
          for (final (i, (icon, label)) in _items.indexed) ...[
            if (i > 0) const SizedBox(width: 12),
            Expanded(
              child: NeuButton(
                key: ValueKey('tab-$i'),
                selected: i == tab,
                onTap: () => onSelect(i),
                height: 58,
                radius: 20,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    ReachIcon(icon, size: 21, color: i == tab ? Neu.strong : Neu.sub),
                    const SizedBox(height: 4),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: i == tab ? FontWeight.w600 : FontWeight.w400,
                        color: i == tab ? Neu.strong : Neu.sub,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 打开 App：吉祥物挥手（关掉吉祥物时只有 Reach 几个字）+ "正在连接电脑…"
class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ValueListenableBuilder(
          valueListenable: Mascot.enabled,
          builder: (_, on, _) => on
              ? Padding(
                  padding: EdgeInsets.only(bottom: 36),
                  child: Mascot(MascotPose.wave, width: 190, height: 184, line: Neu.bg),
                )
              : const SizedBox.shrink(),
        ),
        Text(
          'Reach',
          style: TextStyle(fontSize: 38, fontWeight: FontWeight.w700, color: Neu.strong),
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Neu.green,
                boxShadow: [BoxShadow(color: Neu.green, blurRadius: 8)],
              ),
            ),
            const SizedBox(width: 8),
            Text('正在连接电脑…', style: TextStyle(fontSize: 13, color: Neu.sub)),
          ],
        ),
      ],
    ),
  );
}

/// 连不上电脑：吉祥物趴着睡（关掉吉祥物时是"电脑 + 斜杠"图标），连上后自动回去
class _LostView extends StatelessWidget {
  const _LostView({required this.error, required this.onRetry});

  final String error;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ValueListenableBuilder(
            valueListenable: Mascot.enabled,
            builder: (_, on, _) => on
                ? Mascot(MascotPose.sleep, width: 180, height: 146, line: Neu.bg)
                : NeuBox(
                    radius: 40,
                    width: 80,
                    height: 80,
                    child: Icon(Icons.desktop_access_disabled_rounded, size: 34, color: Neu.sub),
                  ),
          ),
          const SizedBox(height: 24),
          Text(
            '暂时连不上电脑',
            style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700, color: Neu.strong),
          ),
          const SizedBox(height: 10),
          Text(
            '请检查电脑是否开机、Tailscale 是否已连接。\n连接恢复后会自动返回。',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: Neu.sub, height: 1.6),
          ),
          const SizedBox(height: 8),
          Text(
            error,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11.5, color: Neu.faint),
          ),
          const SizedBox(height: 24),
          NeuButton(
            key: const ValueKey('retry'),
            onTap: onRetry,
            width: 200,
            height: 50,
            radius: 25,
            child: Center(
              child: Text(
                '再试一次',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Neu.strong),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
