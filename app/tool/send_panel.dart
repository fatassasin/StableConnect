// 界面编辑器左上角 ≡ 打开的"发文件到手机"面板：
// 把照片、视频拖进来（或点"选择文件"），就加进"等手机来取"列表。不复制文件，只记下位置；
// 手机取走或点 × 只是从列表里去掉，电脑上的原文件不动。手机开着 App 时会自动存进相册。

import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stableconnect/api.dart';

class SendToPhonePanel extends StatefulWidget {
  const SendToPhonePanel({super.key, required this.loadApi, this.pickFiles = _pick, this.pickFolder = _pickFolder});

  /// 连本机遥控器（还没令牌 = null）
  final Future<RemoteApi?> Function() loadApi;

  /// "选择文件"按钮（测试时换掉）
  final Future<List<String>> Function() pickFiles;

  /// "更改…"按钮选文件夹（测试时换掉）。null = 没选
  final Future<String?> Function(String initial) pickFolder;

  static Future<String?> _pickFolder(String initial) => getDirectoryPath(
    initialDirectory: initial.isEmpty || !Directory(initial).existsSync() ? null : initial,
    confirmButtonText: '用这个文件夹',
  );

  static Future<List<String>> _pick() async => [for (final f in await openFiles(confirmButtonText: '发到手机')) f.path];

  @override
  State<SendToPhonePanel> createState() => _SendToPhonePanelState();
}

class _SendToPhonePanelState extends State<SendToPhonePanel> {
  RemoteApi? _api;
  List<RemoteFile>? _files;
  PhoneFolders? _folders;
  String? _error;
  bool _dragging = false;

  bool _adding = false;
  Timer? _refresh;

  @override
  void initState() {
    super.initState();
    _load();
    // 手机取走（删掉）后列表跟着变
    _refresh = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_adding) _load(quiet: true);
    });
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  Future<void> _load({bool quiet = false}) async {
    try {
      final api = _api ??= await widget.loadApi();
      if (api == null) {
        if (mounted) setState(() => _error = '还没连上本机遥控器：请先点工具栏的钥匙图标读取令牌');
        return;
      }
      final files = await api.outbox();
      try {
        _folders ??= await api.folders();
      } on ApiException {
        // 老版本遥控器没有这个接口：不显示文件夹
      }
      if (mounted) {
        setState(() {
          _files = files;
          _error = null;
        });
      }
    } on ApiException catch (e) {
      if (mounted && (!quiet || _files == null)) setState(() => _error = e.message);
    }
  }

  Future<void> _send(List<String> paths) async {
    final api = _api;
    if (api == null || paths.isEmpty || _adding) return;
    setState(() => _adding = true);
    String message;
    var failed = false;
    try {
      message = '${await api.addToOutbox(paths)}，手机开着 App 就会收到';
    } on ApiException catch (e) {
      message = e.message;
      failed = true;
    }
    if (!mounted) return;
    setState(() => _adding = false);
    await _load();
    if (!mounted) return;
    final scheme = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message), backgroundColor: failed ? scheme.error : null));
  }

  Future<void> _remove(RemoteFile f) async {
    try {
      await _api?.removeFromOutbox(f);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    await _load();
  }

  Future<void> _clear() async {
    try {
      await _api?.clearOutbox();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    await _load();
  }

  Widget _folderRow({
    required String key,
    required String label,
    required String? path,
    required VoidCallback onOpen,
    required VoidCallback onChange,
  }) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: text.labelMedium),
                Tooltip(
                  message: path ?? '',
                  child: Text(
                    path ?? '…',
                    key: ValueKey('$key-path'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall,
                  ),
                ),
              ],
            ),
          ),
          IconButton(tooltip: '在电脑上打开', icon: const Icon(Icons.folder_open), onPressed: _api == null ? null : onOpen),
          TextButton(
            key: ValueKey('$key-change'),
            onPressed: _folders == null ? null : onChange,
            child: const Text('更改…'),
          ),
        ],
      ),
    );
  }

  Future<void> _changeFolder() async {
    final current = _folders?.inbox;
    final picked = await widget.pickFolder(current ?? '');
    if (picked == null || picked == current) return;
    await _setInbox(picked);
  }

  Future<void> _setInbox(String folder) async {
    final api = _api;
    if (api == null) return;
    try {
      final saved = await api.setInboxFolder(folder);
      if (!mounted) return;
      setState(() {
        _folders = PhoneFolders(inbox: saved, inboxDefault: _folders?.inboxDefault ?? '');
        _error = null;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _open() async {
    try {
      await _api?.openInboxFolder();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final files = _files ?? const <RemoteFile>[];
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text('发文件到手机', style: text.titleLarge)),
                IconButton(
                  tooltip: '关闭',
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '放进来的照片、视频，手机开着 StableConnect 就会自动存进相册（也可以在手机主页点“从电脑收照片”挑着存）。'
              '不会复制文件，电脑上的原文件不动。',
              style: text.bodySmall,
            ),
            const SizedBox(height: 12),
            DropTarget(
              enable: !_adding,
              onDragEntered: (_) => setState(() => _dragging = true),
              onDragExited: (_) => setState(() => _dragging = false),
              onDragDone: (d) {
                setState(() => _dragging = false);
                _send([for (final f in d.files) f.path]);
              },
              child: AnimatedContainer(
                key: const ValueKey('drop-zone'),
                duration: const Duration(milliseconds: 120),
                height: 150,
                decoration: BoxDecoration(
                  color: _dragging ? scheme.primaryContainer : scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: _dragging ? scheme.primary : scheme.outlineVariant, width: 2),
                ),
                child: _adding
                    ? const Center(child: CircularProgressIndicator())
                    : Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.file_download_outlined, size: 40, color: scheme.primary),
                          const SizedBox(height: 8),
                          Text(_dragging ? '松开就放进去' : '把照片、视频拖到这里'),
                          const SizedBox(height: 8),
                          FilledButton.tonalIcon(
                            key: const ValueKey('pick-files'),
                            onPressed: _api == null
                                ? null
                                : () async {
                                    final paths = await widget.pickFiles();
                                    if (paths.isNotEmpty) await _send(paths);
                                  },
                            icon: const Icon(Icons.folder_open),
                            label: const Text('选择文件…'),
                          ),
                        ],
                      ),
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_error!, style: TextStyle(color: scheme.error)),
              ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _files == null
                        ? '正在读取…'
                        : files.isEmpty
                        ? '没有等手机来取的文件'
                        : '等手机来取（${files.length} 个）',
                    style: text.titleSmall,
                  ),
                ),
                if (files.isNotEmpty)
                  TextButton(key: const ValueKey('outbox-clear'), onPressed: _clear, child: const Text('全部不发了')),
              ],
            ),
            const SizedBox(height: 4),
            Expanded(
              child: ListView(
                children: [
                  for (final f in files)
                    ListTile(
                      key: ValueKey('outbox-${f.name}'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        f.isImage
                            ? Icons.image_outlined
                            : f.isVideo
                            ? Icons.movie_outlined
                            : Icons.insert_drive_file_outlined,
                      ),
                      title: Tooltip(
                        message: f.path ?? f.name,
                        child: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      subtitle: Text(formatSize(f.size)),
                      trailing: IconButton(
                        tooltip: '不发了（只从列表里去掉，原文件不删）',
                        icon: const Icon(Icons.close),
                        onPressed: () => _remove(f),
                      ),
                    ),
                ],
              ),
            ),
            const Divider(),
            Text('电脑上的文件夹', style: text.titleSmall),
            _folderRow(
              key: 'folder-inbox',
              label: '手机传来的存到',
              path: _folders?.inbox,
              onOpen: _open,
              onChange: _changeFolder,
            ),
            if (_folders case final f? when f.inbox != f.inboxDefault && f.inboxDefault.isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: const ValueKey('folders-default'),
                  onPressed: () => _setInbox(''),
                  child: const Text('恢复默认位置（图片\\StableConnect\\来自手机）'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
