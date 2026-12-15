import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../app_mode.dart';
import '../app_settings_sync.dart';
import '../live/live_prefs.dart';
import '../photo_sync.dart';
import '../settings.dart';
import '../ui/appearance.dart';
import '../ui/mascot.dart';
import '../ui/neu.dart';
import '../ui/reach_icons.dart';
import '../ui/sfx.dart';
import '../update.dart';

/// 设置页：连接到电脑（地址、端口、令牌，可以先测试再保存）、外观（浅色 / 深色、吉祥物）、
/// 声音和震动、照片、其他。
/// 第一次打开 App 时单独弹出来（只有连接那一块），平时是底部"设置"那一页
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.initial,
    this.firstRun = false,
    this.onSaved,
    this.connectedHost,
    this.onEditLayout,
  });

  final ConnectionSettings initial;
  final bool firstRun;

  /// 放在底部"设置"页里：保存后调用它（null = 单独一页，保存后关掉这一页）
  final ValueChanged<ConnectionSettings>? onSaved;

  /// 现在连着的电脑名（标题旁边显示"XX 已连接"）
  final String? connectedHost;
  final VoidCallback? onEditLayout;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final _host = TextEditingController(text: widget.initial.host);
  late final _port = TextEditingController(text: '${widget.initial.port}');
  late final _token = TextEditingController(text: widget.initial.token);
  final _formKey = GlobalKey<FormState>();
  bool _busy = false;
  bool _showToken = false;
  String? _result;
  bool _resultOk = false;

  /// 连接那一块展开着（第一次、还没填好、或者点了标题）
  late bool _open = widget.firstRun || !widget.initial.isComplete;

  /// 记住实时画面（存在实时画面的设置里，手机和电脑共用）。null = 还在读
  bool? _resumeLive;
  String? _codec;
  bool? _rememberRate, _fastRecover, _autoQuality, _pcAudio;
  int? _fec;

  /// 虚拟屏驱动常驻（只在电脑上的界面编辑器里显示，存在电脑的 prefs-pc.json）。null = 还在读
  bool? _vkeep;

  RemoteApi? get _api => widget.initial.isComplete ? widget.initial.toApi() : null;

  @override
  void initState() {
    super.initState();
    if (!widget.firstRun) _loadLive();
    if (!widget.firstRun && AppMode.onServerPc) _loadPc();
  }

  Future<void> _loadPc() async {
    try {
      final m = await _api?.prefs('pc');
      if (mounted) setState(() => _vkeep = m?['vkeep'] as bool? ?? false);
    } catch (_) {
      if (mounted) setState(() => _vkeep = false);
    }
  }

  Future<void> _setKeep(bool v) async {
    setState(() => _vkeep = v);
    final api = _api;
    if (api == null) return;
    try {
      final m = await api.prefs('pc') ?? {};
      await api.savePrefs('pc', {...m, 'vkeep': v});
    } catch (_) {}
  }

  Future<void> _loadLive() async {
    final p = await LivePrefs.load(api: _api);
    if (mounted) {
      setState(() {
        _resumeLive = p.resumeLive;
        _codec = p.codec;
        _rememberRate = p.rememberRate;
        _autoQuality = p.autoQuality;
        _pcAudio = p.pcAudio;
        _fastRecover = p.fastRecover;
        _fec = p.fec;
      });
    }
  }

  /// 改一项实时画面的设置（和实时画面里的设置存在一起，电脑上也存一份）
  Future<void> _setLive(void Function(LivePrefs p) edit) async {
    final api = _api;
    final p = await LivePrefs.load(api: api);
    edit(p);
    await p.save(api: api);
  }

  Future<void> _setResumeLive(bool v) async {
    setState(() => _resumeLive = v);
    await _setLive((p) => p.resumeLive = v);
  }

  Future<void> _setCodec(String v) async {
    setState(() => _codec = v);
    await _setLive((p) => p.codec = v);
  }

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _token.dispose();
    super.dispose();
  }

  ConnectionSettings get _current => ConnectionSettings(
    host: _host.text.trim(),
    port: int.tryParse(_port.text.trim()) ?? 0,
    token: _token.text.trim(),
  );

  Future<bool> _test() async {
    if (!_formKey.currentState!.validate()) return false;
    setState(() {
      _busy = true;
      _result = null;
    });
    try {
      final s = await _current.toApi().status();
      if (mounted) {
        setState(() {
          _resultOk = true;
          _result = '连接成功：${s.host}';
        });
      }
      return true;
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _resultOk = false;
          _result = e.message;
        });
      }
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (!await _test()) return;
    await SettingsStore.save(_current);
    if (!mounted) return;
    if (widget.onSaved case final cb?) {
      cb(_current);
    } else {
      Navigator.of(context).pop(_current);
    }
  }

  Widget _field(
    TextEditingController c,
    String label, {
    String? hint,
    Widget? suffix,
    bool obscure = false,
    TextInputType? keyboard,
    List<TextInputFormatter>? formatters,
    String? Function(String?)? validator,
  }) => NeuBox(
    style: NeuStyle.inset,
    radius: 16,
    padding: const EdgeInsets.fromLTRB(16, 2, 6, 2),
    child: TextFormField(
      controller: c,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: !obscure,
      keyboardType: keyboard,
      inputFormatters: formatters,
      validator: validator,
      style: TextStyle(fontSize: 15, color: Neu.strong),
      cursorColor: Neu.strong,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        labelStyle: TextStyle(color: Neu.sub),
        floatingLabelStyle: TextStyle(color: Neu.sub),
        hintStyle: TextStyle(color: Neu.faint),
        border: InputBorder.none,
        errorStyle: TextStyle(color: Neu.red),
        suffixIcon: suffix,
      ),
    ),
  );

  Widget _connection() {
    final host = widget.connectedHost;
    return NeuBox(
      radius: 24,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.firstRun ? null : () => setState(() => _open = !_open),
            child: Row(
              children: [
                Text(
                  '连接到电脑',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Neu.strong),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: host == null
                      ? const SizedBox()
                      : Align(
                          alignment: Alignment.centerRight,
                          child: NeuPill(text: '$host 已连接'),
                        ),
                ),
                if (!widget.firstRun) ...[
                  const SizedBox(width: 6),
                  AnimatedRotation(
                    turns: _open ? 0.25 : 0,
                    duration: const Duration(milliseconds: 160),
                    child: ReachIcon('chev', size: 18, color: Neu.sub),
                  ),
                ],
              ],
            ),
          ),
          if (_open) ...[
            if (widget.firstRun) ...[
              const SizedBox(height: 10),
              Text(
                '在电脑上打开遥控器，它会显示手机访问地址；令牌在电脑的 data\\config.json 里。',
                style: TextStyle(fontSize: 12.5, color: Neu.sub, height: 1.5),
              ),
            ],
            const SizedBox(height: 14),
            _field(
              _host,
              '电脑地址（Tailscale IP）',
              hint: '100.x.x.x',
              keyboard: TextInputType.url,
              validator: (v) => (v == null || v.trim().isEmpty) ? '请填写电脑地址' : null,
            ),
            const SizedBox(height: 12),
            _field(
              _port,
              '端口',
              keyboard: TextInputType.number,
              formatters: [FilteringTextInputFormatter.digitsOnly],
              validator: (v) {
                final p = int.tryParse(v?.trim() ?? '');
                return (p == null || p < 1 || p > 65535) ? '端口应为 1~65535' : null;
              },
            ),
            const SizedBox(height: 12),
            _field(
              _token,
              '令牌',
              hint: 'xxxx-xxxx-xxxx-xxxx',
              obscure: !_showToken,
              suffix: IconButton(
                icon: Icon(_showToken ? Icons.visibility_off_rounded : Icons.visibility_rounded, color: Neu.sub),
                onPressed: () => setState(() => _showToken = !_showToken),
              ),
              validator: (v) => (v == null || v.trim().isEmpty) ? '请填写令牌' : null,
            ),
            if (_result != null)
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: Row(
                  children: [
                    Icon(
                      _resultOk ? Icons.check_circle_rounded : Icons.error_rounded,
                      size: 18,
                      color: _resultOk ? Neu.green : Neu.red,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(_result!, style: TextStyle(fontSize: 13, color: Neu.text)),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: NeuButton(
                    key: const ValueKey('settings-test'),
                    onTap: _busy ? null : _test,
                    height: 48,
                    radius: 24,
                    child: Center(
                      child: Text(
                        '测试连接',
                        style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: Neu.strong),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: NeuButton(
                    key: const ValueKey('settings-save'),
                    onTap: _busy ? null : _save,
                    height: 48,
                    radius: 24,
                    child: Center(
                      child: _busy
                          ? SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Neu.strong),
                            )
                          : Text(
                              '保存',
                              style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: Neu.strong),
                            ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 24, 0, 10),
    child: Text(text, style: Neu.label),
  );

  Widget _toggle(String title, String? subtitle, bool value, ValueChanged<bool> onChanged, {Key? key}) => NeuRow(
    title: title,
    subtitle: subtitle,
    trailing: NeuToggle(key: key, value: value, onChanged: onChanged),
  );

  /// 改一个共用设置：本机先改好，再存到电脑上（界面编辑器那边下次刷新就一样了）
  Future<void> _shared(Future<void> Function() change) async {
    final done = change();
    setState(() {});
    await done;
    AppSettingsSync.push();
  }

  @override
  Widget build(BuildContext context) {
    final list = Form(
      key: _formKey,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(22, 12, 22, 28),
        children: [
          Text(widget.firstRun ? '连接到电脑' : '设置', style: Neu.title),
          const SizedBox(height: 18),
          _connection(),
          if (!widget.firstRun) ...[
            _heading('外观'),
            NeuGroup(
              children: [
                const NeuRow(title: '颜色', subtitle: '深色是碳黑雾面，浅色是白灰雾面；跟随系统 = 手机开深色模式时用深色'),
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: ValueListenableBuilder(
                    valueListenable: Appearance.mode,
                    builder: (context, mode, _) => NeuSegmented<String>(
                      key: const ValueKey('appearance-choice'),
                      items: const [('system', '跟随系统'), ('light', '浅色'), ('dark', '深色')],
                      value: mode,
                      onChanged: (v) => _shared(() => Appearance.set(v)),
                    ),
                  ),
                ),
                ValueListenableBuilder(
                  valueListenable: Mascot.enabled,
                  builder: (context, on, _) => _toggle(
                    '吉祥物',
                    '打开 App、提示、空白页和连不上时出现',
                    on,
                    (v) => _shared(() => Mascot.set(v)),
                    key: const ValueKey('mascot-toggle'),
                  ),
                ),
                // 电脑上的界面编辑器一直不画光晕，这个开关只给手机
                if (!AppMode.onServerPc)
                  ValueListenableBuilder(
                    valueListenable: MistBackground.glow,
                    builder: (context, on, _) => _toggle(
                      '背景光晕',
                      '背景左上、右下两团淡淡的光；关掉就是纯色底（只在这台设备上）',
                      on,
                      MistBackground.set,
                      key: const ValueKey('glow-toggle'),
                    ),
                  ),
              ],
            ),
            _heading('声音和震动'),
            // 电脑上的界面编辑器改了，这里跟着刷新
            ValueListenableBuilder(
              valueListenable: AppSettingsSync.revision,
              builder: (context, _, _) => NeuGroup(
                children: [
                  _toggle('按键声音', '按按钮时轻轻一声', Sfx.keys.value, (v) => _shared(() => Sfx.keys.set(v))),
                  _toggle('滑条刻度声音', '拖动时一格一响', Sfx.ticks.value, (v) => _shared(() => Sfx.ticks.set(v))),
                  _toggle('震动', null, Sfx.haptics.value, (v) => _shared(() => Sfx.haptics.set(v))),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 8, 6, 0),
              child: Text('外观、声音和震动在手机和电脑上的界面编辑器之间共用', style: TextStyle(color: Neu.faint, fontSize: 12)),
            ),
            _heading('打开 App 时'),
            NeuGroup(
              children: [
                _toggle(
                  '记住实时画面',
                  '上次关 App 时停在实时画面，下次打开就直接进去',
                  _resumeLive ?? true,
                  _setResumeLive,
                  key: const ValueKey('resume-live-toggle'),
                ),
              ],
            ),
            _heading('实时画面'),
            NeuGroup(
              children: [
                const NeuRow(title: '视频格式', subtitle: 'H.265 同样清晰省 30–40% 流量，用流量或网不好时更稳；H.264 兼容最好。下次连接时生效'),
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: NeuSegmented<String>(
                    key: const ValueKey('codec-choice'),
                    items: const [('h264', 'H.264 兼容最好'), ('h265', 'H.265 省流量')],
                    value: _codec ?? 'h264',
                    onChanged: _setCodec,
                  ),
                ),
                _toggle(
                  '在手机上放电脑的声音',
                  '电脑正在放的声音（视频、音乐、提示音）手机上同时放出来，音量用手机的音量键调。'
                      '多用大约 0.1 Mbps 流量；电脑那边照样有声音。下次连接时生效',
                  _pcAudio ?? true,
                  (v) {
                    setState(() => _pcAudio = v);
                    _setLive((p) => p.pcAudio = v);
                  },
                  key: const ValueKey('pc-audio-setting'),
                ),
                _toggle(
                  '网差时自动降低清晰度',
                  '网变差时电脑先把画面变糊一点，保证不卡；网好了再慢慢变清楚。'
                      '关掉后一直按选的画质发：网好时一样清楚，网差时会卡、会花，但不会变糊。下次连接时生效',
                  _autoQuality ?? true,
                  (v) {
                    setState(() => _autoQuality = v);
                    _setLive((p) => p.autoQuality = v);
                  },
                  key: const ValueKey('auto-quality'),
                ),
                if (_autoQuality ?? true)
                  _toggle(
                    '按线路记住画质',
                    '电脑记下局域网、直连、中转各自上次稳定在哪一档，下次直接从那一档开始，差网络下开头不用先卡几秒'
                        '（网络变好会自动往上加）。下次连接时生效',
                    _rememberRate ?? true,
                    (v) {
                      setState(() => _rememberRate = v);
                      _setLive((p) => p.rememberRate = v);
                    },
                    key: const ValueKey('remember-rate'),
                  ),
                _toggle(
                  '丢包后恢复更快',
                  '电脑每 1 秒发一个完整画面（平时 2 秒）：网不好把画面弄花后，最多 1 秒就恢复。'
                      '不多用流量，但同样流量下画面会稍微糊一点。下次连接时生效',
                  _fastRecover ?? false,
                  (v) {
                    setState(() => _fastRecover = v);
                    _setLive((p) => p.fastRecover = v);
                  },
                  key: const ValueKey('fast-recover'),
                ),
                const NeuRow(
                  title: '纠错包',
                  subtitle:
                      '电脑多发一些"备用零件"，路上丢了包手机自己拼回来，不用等电脑重发：画面等待短一半，'
                      '连着丢几个包时也少丢很多帧。代价是多用选的那么多流量。'
                      '"自动"：电脑每秒看路上丢了多少包、延迟和码率，在不发 / 15% / 30% / 50% 之间自己调，'
                      '网好时不多用流量。下次连接时生效',
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: NeuSegmented<int>(
                    key: const ValueKey('fec-choice'),
                    items: const [(LivePrefs.fecAuto, '自动'), (0, '关'), (15, '少 15%'), (30, '多 30%')],
                    value: _fec ?? 0,
                    onChanged: (v) {
                      setState(() => _fec = v);
                      _setLive((p) => p.fec = v);
                    },
                  ),
                ),
              ],
            ),
            // 只在电脑上的界面编辑器里：电脑自己的设置
            if (AppMode.onServerPc) ...[
              _heading('这台电脑'),
              NeuGroup(
                children: [
                  _toggle(
                    '虚拟屏驱动常驻',
                    '虚拟屏幕的驱动一直开着（不看时虚拟屏幕不在桌面上，电脑上看不出多一块屏）。'
                        '第一次进实时画面不用再等 3–5 秒开驱动。关掉后，不看 15 分钟自动关驱动',
                    _vkeep ?? false,
                    _setKeep,
                    key: const ValueKey('vkeep-toggle'),
                  ),
                ],
              ),
            ],
            if (PhotoSync.supported) ...[
              _heading('照片'),
              const NeuGroup(children: [PhotoSyncTile()]),
            ],
            _heading('其他'),
            NeuGroup(
              children: [
                if (widget.onEditLayout case final edit?)
                  NeuRow(
                    title: '编辑主页',
                    subtitle: '按钮的顺序、名字、图标（也可以在主页长按任意按钮）',
                    trailing: ReachIcon('chev', size: 18, color: Neu.sub),
                    onTap: edit,
                  ),
                NeuRow(
                  title: 'App 版本',
                  trailing: Text(
                    appBuild > 0 ? '第 $appBuild 版' : '开发版',
                    style: TextStyle(fontSize: 13, color: Neu.sub),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
    if (widget.onSaved != null) return list;
    // 单独一页（第一次打开 App）
    return NeuPage(child: SafeArea(child: list));
  }
}
