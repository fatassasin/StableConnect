import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../photo_sync.dart';
import '../settings.dart';
import '../update.dart';

/// 连接设置页：填电脑的 Tailscale 地址、端口和令牌，可以先测试再保存。
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.initial, this.firstRun = false});

  final ConnectionSettings initial;
  final bool firstRun;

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
      setState(() {
        _resultOk = true;
        _result = '连接成功：${s.host}';
      });
      return true;
    } on ApiException catch (e) {
      setState(() {
        _resultOk = false;
        _result = e.message;
      });
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (!await _test()) return;
    await SettingsStore.save(_current);
    if (mounted) Navigator.of(context).pop(_current);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(widget.firstRun ? '连接到电脑' : '连接设置'), automaticallyImplyLeading: !widget.firstRun),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text('在电脑上打开遥控器，它会显示手机访问地址；令牌在电脑的 data\\config.json 里。', style: TextStyle(color: scheme.onSurfaceVariant)),
            const SizedBox(height: 20),
            TextFormField(
              controller: _host,
              decoration: const InputDecoration(
                labelText: '电脑地址（Tailscale IP）',
                hintText: '100.x.x.x',
                border: OutlineInputBorder(),
              ),
              keyboardType: TextInputType.url,
              autocorrect: false,
              validator: (v) => (v == null || v.trim().isEmpty) ? '请填写电脑地址' : null,
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _port,
              decoration: const InputDecoration(labelText: '端口', border: OutlineInputBorder()),
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              validator: (v) {
                final p = int.tryParse(v?.trim() ?? '');
                return (p == null || p < 1 || p > 65535) ? '端口应为 1~65535' : null;
              },
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _token,
              obscureText: !_showToken,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: '令牌',
                hintText: 'xxxx-xxxx-xxxx-xxxx',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(_showToken ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => setState(() => _showToken = !_showToken),
                ),
              ),
              validator: (v) => (v == null || v.trim().isEmpty) ? '请填写令牌' : null,
            ),
            const SizedBox(height: 20),
            if (_result != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Row(
                  children: [
                    Icon(_resultOk ? Icons.check_circle : Icons.error, color: _resultOk ? Colors.green : scheme.error),
                    const SizedBox(width: 8),
                    Expanded(child: Text(_result!)),
                  ],
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(onPressed: _busy ? null : _test, child: const Text('测试连接')),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: _busy ? null : _save,
                    child: _busy
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('保存'),
                  ),
                ),
              ],
            ),
            if (PhotoSync.supported && !widget.firstRun) ...[
              const SizedBox(height: 24),
              Text('照片', style: Theme.of(context).textTheme.titleMedium),
              const PhotoSyncTile(),
            ],
            const SizedBox(height: 24),
            Text(
              appBuild > 0 ? 'App 版本：第 $appBuild 版' : 'App 版本：电脑上编译的开发版',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
