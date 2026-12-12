import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../settings.dart';
import 'live_screen.dart';
import 'screenshot_screen.dart';
import 'settings_screen.dart';

/// 主界面：电脑状态 + 电源 + 声音/播放 + 剪贴板 + 截图 + 打开程序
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
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  // App 切到后台就停掉自动刷新，回到前台立刻刷新一次
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _startPolling();
    } else if (state == AppLifecycleState.paused) {
      _timer?.cancel();
    }
  }

  Future<void> _init() async {
    final s = await SettingsStore.load();
    if (!mounted) return;
    if (!s.isComplete) {
      final saved = await Navigator.of(context).push<ConnectionSettings>(
        MaterialPageRoute(builder: (_) => SettingsScreen(initial: s, firstRun: true)),
      );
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
    _startPolling();
    _loadApps();
  }

  void _startPolling() {
    _timer?.cancel();
    if (_api == null) return;
    _refreshStatus();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _refreshStatus());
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

  Future<void> _openSettings() async {
    final current = _settings ?? ConnectionSettings.defaults;
    final saved = await Navigator.of(context).push<ConnectionSettings>(
      MaterialPageRoute(builder: (_) => SettingsScreen(initial: current)),
    );
    if (saved != null) _apply(saved);
  }

  void _toast(String text, {bool error = false}) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: error ? Theme.of(context).colorScheme.error : null,
      duration: const Duration(seconds: 2),
    ));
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
        title: const Text('StableConnect'),
        actions: [
          IconButton(icon: const Icon(Icons.settings), onPressed: _openSettings, tooltip: '连接设置'),
        ],
      ),
      body: api == null
          ? Center(
              child: FilledButton(onPressed: _openSettings, child: const Text('设置连接')),
            )
          : RefreshIndicator(
              onRefresh: () async {
                await Future.wait([_refreshStatus(), _loadApps()]);
              },
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                children: [
                  _StatusCard(status: _status, error: _statusError),
                  const SizedBox(height: 16),
                  _Section(title: '电源', children: [
                    _ActionTile(icon: Icons.lock, label: '锁屏', onTap: () => _run((a) => a.lock())),
                    _ActionTile(
                        icon: Icons.desktop_access_disabled,
                        label: '关显示器',
                        onTap: () => _run((a) => a.monitorOff())),
                    _ActionTile(
                      icon: Icons.bedtime,
                      label: '睡眠',
                      onTap: () async {
                        if (await _confirm('让电脑睡眠？', '睡眠后要在电脑上按键或按电源键唤醒，手机无法再连上它。', '睡眠')) {
                          await _run((a) => a.sleep());
                        }
                      },
                    ),
                    _ActionTile(
                      icon: Icons.power_settings_new,
                      label: '关机',
                      onTap: () async {
                        if (await _confirm('60 秒后关机？', '在倒计时结束前可以点“取消关机”。', '关机')) {
                          await _run((a) => a.shutdown(delaySeconds: 60));
                        }
                      },
                    ),
                    _ActionTile(
                        icon: Icons.cancel_outlined,
                        label: '取消关机',
                        onTap: () => _run((a) => a.cancelShutdown())),
                  ]),
                  const SizedBox(height: 16),
                  _Section(title: '声音和播放', children: [
                    _ActionTile(
                        icon: Icons.volume_down,
                        label: '音量 −',
                        onTap: () => _run((a) => a.key('down', times: 2), quiet: true)),
                    _ActionTile(
                        icon: Icons.volume_up,
                        label: '音量 +',
                        onTap: () => _run((a) => a.key('up', times: 2), quiet: true)),
                    _ActionTile(
                        icon: Icons.volume_off,
                        label: '静音',
                        onTap: () => _run((a) => a.key('mute'), quiet: true)),
                    _ActionTile(
                        icon: Icons.skip_previous,
                        label: '上一首',
                        onTap: () => _run((a) => a.key('prev'), quiet: true)),
                    _ActionTile(
                        icon: Icons.play_arrow,
                        label: '播放/暂停',
                        onTap: () => _run((a) => a.key('playpause'), quiet: true)),
                    _ActionTile(
                        icon: Icons.skip_next,
                        label: '下一首',
                        onTap: () => _run((a) => a.key('next'), quiet: true)),
                  ]),
                  const SizedBox(height: 16),
                  _Section(title: '剪贴板和屏幕', children: [
                    _ActionTile(icon: Icons.upload, label: '手机→电脑', onTap: _sendClipboard),
                    _ActionTile(icon: Icons.download, label: '电脑→手机', onTap: _fetchClipboard),
                    _ActionTile(
                      icon: Icons.live_tv,
                      label: '实时画面',
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => LiveScreen(api: api)),
                      ),
                    ),
                    _ActionTile(
                      icon: Icons.screenshot_monitor,
                      label: '截图',
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => ScreenshotScreen(api: api)),
                      ),
                    ),
                  ]),
                  if (_apps.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    _Section(title: '打开程序', children: [
                      for (final name in _apps)
                        _ActionTile(
                            icon: Icons.apps, label: name, onTap: () => _run((a) => a.launchApp(name))),
                    ]),
                  ],
                ],
              ),
            ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.status, required this.error});

  final PcStatus? status;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final s = status;
    final online = error == null && s != null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: online ? Colors.green : (error != null ? scheme.error : scheme.outline),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    s?.host ?? '电脑',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (s != null)
                  Text('已开机 ${s.uptime}', style: TextStyle(color: scheme.onSurfaceVariant)),
              ],
            ),
            const SizedBox(height: 14),
            if (error != null)
              Text(error!, style: TextStyle(color: scheme.error))
            else if (s == null)
              const LinearProgressIndicator()
            else ...[
              _Meter(label: 'CPU', percent: s.cpuPercent),
              const SizedBox(height: 10),
              _Meter(
                label: '内存',
                percent: s.memoryPercent.toDouble(),
                suffix: ' / ${s.memoryTotalGB.toStringAsFixed(0)} GB',
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Meter extends StatelessWidget {
  const _Meter({required this.label, required this.percent, this.suffix = ''});

  final String label;
  final double percent;
  final String suffix;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        SizedBox(width: 40, child: Text(label)),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (percent / 100).clamp(0, 1),
              minHeight: 8,
              backgroundColor: scheme.surfaceContainerHighest,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Text('${percent.toStringAsFixed(0)}%$suffix'),
      ],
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
  const _ActionTile({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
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
