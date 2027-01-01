// 界面编辑器左上角 ≡ 打开的"发到手机"面板：
// 把照片、视频拖进来（或点"选择文件"），就加进"等手机来取"列表。不复制文件，只记下位置；
// 手机取走或点 × 只是从列表里去掉，电脑上的原文件不动。手机开着 App 时会自动存进相册。
// "发送剪贴板"把电脑剪贴板里的文字发过去，手机开着 App 时自动放进手机剪贴板。

import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stableconnect/api.dart';
import 'package:stableconnect/ui/neu.dart';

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
  ({String id, String text})? _clip;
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
      ({String id, String text})? clip;
      try {
        clip = await api.phoneClip();
      } on ApiException {
        // 老版本遥控器没有这个接口
      }
      if (mounted) {
        setState(() {
          _files = files;
          _clip = clip;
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

  Future<void> _sendClip() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    String? error;
    try {
      if (text.isEmpty) {
        error = '电脑剪贴板里没有文字';
      } else {
        await _api?.sendClipToPhone(text);
      }
    } on ApiException catch (e) {
      error = e.message;
    }
    if (error == null) await _load();
    if (mounted) setState(() => _error = error);
  }

  Future<void> _removeClip() async {
    try {
      if (_clip case final c?) await _api?.removePhoneClip(c.id);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    await _load();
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
    await _removeClip();
  }

  Widget _folderRow({
    required String key,
    required String label,
    required String? path,
    required VoidCallback onOpen,
    required VoidCallback onChange,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: TextStyle(fontSize: 12.5, color: Neu.sub)),
                const SizedBox(height: 2),
                Tooltip(
                  message: path ?? '',
                  child: Text(
                    path ?? '…',
                    key: ValueKey('$key-path'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: Neu.faint),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '在电脑上打开',
            icon: Icon(Icons.folder_open_rounded, color: Neu.sub, size: 20),
            onPressed: _api == null ? null : onOpen,
          ),
          TextButton(
            key: ValueKey('$key-change'),
            onPressed: _folders == null ? null : onChange,
            child: Text('更改…', style: TextStyle(color: Neu.strong)),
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
    final files = _files ?? const <RemoteFile>[];
    final waiting = files.length + (_clip == null ? 0 : 1);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 18, 18, 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '发到手机',
                    style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700, color: Neu.text),
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  icon: Icon(Icons.close_rounded, color: Neu.sub),
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '放进来的照片、视频，手机开着 Reach 就会自动存进相册（也可以在手机主页点“从电脑收照片”挑着存）。'
              '不会复制文件，电脑上的原文件不动。',
              style: TextStyle(fontSize: 12, color: Neu.faint, height: 1.5),
            ),
            const SizedBox(height: 16),
            DropTarget(
              enable: !_adding,
              onDragEntered: (_) => setState(() => _dragging = true),
              onDragExited: (_) => setState(() => _dragging = false),
              onDragDone: (d) {
                setState(() => _dragging = false);
                _send([for (final f in d.files) f.path]);
              },
              // 凹进去的一块；拖着文件进来时变成鼓起来的
              child: NeuBox(
                key: const ValueKey('drop-zone'),
                style: _dragging ? NeuStyle.raised : NeuStyle.inset,
                radius: 24,
                height: 170,
                child: _adding
                    ? Center(child: CircularProgressIndicator(color: Neu.sub, strokeWidth: 2.5))
                    : Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.file_download_outlined, size: 36, color: _dragging ? Neu.strong : Neu.sub),
                          const SizedBox(height: 8),
                          Text(_dragging ? '松开就放进去' : '把照片、视频拖到这里', style: TextStyle(fontSize: 13.5, color: Neu.text)),
                          const SizedBox(height: 14),
                          NeuButton(
                            key: const ValueKey('pick-files'),
                            onTap: _api == null
                                ? null
                                : () async {
                                    final paths = await widget.pickFiles();
                                    if (paths.isNotEmpty) await _send(paths);
                                  },
                            height: 40,
                            radius: 20,
                            padding: const EdgeInsets.symmetric(horizontal: 18),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.folder_open_rounded, size: 18, color: Neu.strong),
                                const SizedBox(width: 8),
                                Text('选择文件…', style: TextStyle(fontSize: 13.5, color: Neu.strong)),
                              ],
                            ),
                          ),
                        ],
                      ),
              ),
            ),
            const SizedBox(height: 14),
            NeuButton(
              key: const ValueKey('send-clip'),
              onTap: _api == null ? null : _sendClip,
              height: 46,
              radius: 23,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.content_paste_go_rounded, size: 18, color: Neu.strong),
                  const SizedBox(width: 8),
                  Text('发送剪贴板', style: TextStyle(fontSize: 13.5, color: Neu.strong)),
                ],
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(_error!, style: TextStyle(color: Neu.red, fontSize: 12.5)),
              ),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _files == null
                        ? '正在读取…'
                        : waiting == 0
                        ? '没有等手机来取的'
                        : '等手机来取（$waiting 个）',
                    style: Neu.label,
                  ),
                ),
                if (waiting > 0)
                  TextButton(
                    key: const ValueKey('outbox-clear'),
                    onPressed: _clear,
                    child: Text('全部不发了', style: TextStyle(color: Neu.sub, fontSize: 12.5)),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Expanded(
              child: ListView(
                children: [
                  if (_clip case final c?)
                    ListTile(
                      key: const ValueKey('outbox-clip'),
                      dense: true,
                      contentPadding: const EdgeInsets.only(left: 4),
                      leading: Icon(Icons.content_paste_rounded, color: Neu.sub),
                      title: Text(
                        c.text.trim().replaceAll(RegExp(r'\s+'), ' '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Neu.text, fontSize: 13.5),
                      ),
                      subtitle: Text('剪贴板', style: TextStyle(color: Neu.faint, fontSize: 11.5)),
                      trailing: IconButton(
                        tooltip: '不发了',
                        icon: Icon(Icons.close, color: Neu.sub, size: 18),
                        onPressed: _removeClip,
                      ),
                    ),
                  for (final f in files)
                    ListTile(
                      key: ValueKey('outbox-${f.name}'),
                      dense: true,
                      contentPadding: const EdgeInsets.only(left: 4),
                      leading: Icon(
                        f.isImage
                            ? Icons.image_outlined
                            : f.isVideo
                            ? Icons.movie_outlined
                            : Icons.insert_drive_file_outlined,
                        color: Neu.sub,
                      ),
                      title: Tooltip(
                        message: f.path ?? f.name,
                        child: Text(
                          f.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Neu.text, fontSize: 13.5),
                        ),
                      ),
                      subtitle: Text(formatSize(f.size), style: TextStyle(color: Neu.faint, fontSize: 11.5)),
                      trailing: IconButton(
                        tooltip: '不发了（只从列表里去掉，原文件不删）',
                        icon: Icon(Icons.close, color: Neu.sub, size: 18),
                        onPressed: () => _remove(f),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            NeuGroup(
              padding: const EdgeInsets.fromLTRB(16, 6, 6, 12),
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('电脑上的文件夹', style: TextStyle(fontSize: 13.5, color: Neu.text)),
                ),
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
                      child: Text('恢复默认位置（图片\\StableConnect\\来自手机）', style: TextStyle(color: Neu.sub, fontSize: 12.5)),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
