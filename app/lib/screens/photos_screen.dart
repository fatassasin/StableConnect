import 'dart:async';
import 'dart:io';

import 'package:gal/gal.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../api.dart';

// ═══════════════════════════════════════════════════════════════════════════
// 手机 ↔ 电脑传照片和视频
//   "照片传到电脑"：从相簿里选（可以多选），传到电脑的 图片\StableConnect\来自手机
//   "从电脑收照片"：电脑上放进 图片\StableConnect\发到手机 的文件（界面编辑器左上角 ≡ 里拖进去），
//                  照片和视频存进手机相册，别的文件存进"文件"App → 我的 iPhone → StableConnect
// ═══════════════════════════════════════════════════════════════════════════

/// 进度：已完成 / 总共（字节），第几个 / 一共几个
class TransferProgress {
  const TransferProgress(this.index, this.count, this.done, this.total, this.name);
  final int index, count, done, total;
  final String name;
  double? get fraction => total > 0 ? done / total : null;
}

/// 传输过程中显示的对话框：进度条 + 取消。cancel 被完成 = 用户点了取消
Future<T> runWithProgress<T>(
  BuildContext context, {
  required String title,
  required Future<T> Function(ValueNotifier<TransferProgress?> progress, Future<void> cancel) work,
}) async {
  final progress = ValueNotifier<TransferProgress?>(null);
  final cancel = Completer<void>();
  final navigator = Navigator.of(context);
  var open = true;
  unawaited(
    showDialog<void>(
      context: context,
      // 和下面 pop 用同一个导航：界面编辑器里 App 外面还套着一层，开在最外层的话关不掉
      useRootNavigator: false,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(title),
          content: ValueListenableBuilder(
            valueListenable: progress,
            builder: (context, p, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(key: const ValueKey('transfer-progress'), value: p?.fraction),
                const SizedBox(height: 12),
                Text(
                  p == null
                      ? '准备中…'
                      : '${p.count > 1 ? '第 ${p.index + 1} / ${p.count} 个 · ' : ''}'
                            '${formatSize(p.done)}${p.total > 0 ? ' / ${formatSize(p.total)}' : ''}',
                ),
                if (p != null)
                  Text(
                    p.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                if (!cancel.isCompleted) cancel.complete();
              },
              child: const Text('取消'),
            ),
          ],
        ),
      ),
    ).whenComplete(() => open = false),
  );
  try {
    return await work(progress, cancel.future);
  } finally {
    if (open) navigator.pop();
    progress.dispose();
  }
}

// ── 照片传到电脑 ──────────────────────────────────────────────────────────

/// 从相簿选照片/视频传到电脑。返回给用户看的结果（null = 没选）
Future<String?> sendPhotosToPc(BuildContext context, RemoteApi api, {ImagePicker? picker}) async {
  // 系统的照片选择器：不用给 App 读整个相册的权限，选了哪些才给哪些
  final picked = await (picker ?? ImagePicker()).pickMultipleMedia(requestFullMetadata: false);
  if (picked.isEmpty || !context.mounted) return null;

  final stamp = _stamp(DateTime.now());
  final files = [
    for (var i = 0; i < picked.length; i++) (File(picked[i].path), uploadName(picked[i].name, stamp, i, picked.length)),
  ];
  final sizes = [for (final f in files) await f.$1.length()];
  final total = sizes.fold(0, (a, b) => a + b);
  if (!context.mounted) return null;

  var sentCount = 0;
  var folder = '';
  try {
    await runWithProgress<void>(
      context,
      title: '正在传到电脑',
      work: (progress, cancel) async {
        var before = 0;
        for (var i = 0; i < files.length; i++) {
          final (file, name) = files[i];
          final r = await api.uploadFile(
            file,
            name: name,
            cancel: cancel,
            onProgress: (sent, _) => progress.value = TransferProgress(i, files.length, before + sent, total, name),
          );
          folder = r.folder;
          before += sizes[i];
          sentCount++;
        }
      },
    );
  } on ApiException catch (e) {
    return sentCount == 0 ? e.message : '传了 $sentCount 个，剩下的没传：${e.message}';
  } finally {
    // 选择器复制出来的临时文件，传完就删
    for (final (file, _) in files) {
      if (file.path.startsWith(Directory.systemTemp.path)) unawaited(file.delete().then((_) {}, onError: (_) {}));
    }
  }
  return '已传 $sentCount 个到电脑${folder.isEmpty ? '' : '：$folder'}';
}

/// 选择器给的临时文件名（image_picker_xxx、一长串编号）没意义，换成 IMG_日期_时间
String uploadName(String original, String stamp, int index, int count) {
  final dot = original.lastIndexOf('.');
  final ext = dot > 0 ? original.substring(dot).toLowerCase() : '';
  final stem = dot > 0 ? original.substring(0, dot) : original;
  final meaningless =
      stem.isEmpty ||
      stem.startsWith('image_picker') ||
      RegExp(r'^[0-9A-Fa-f-]{20,}$').hasMatch(stem) ||
      RegExp(r'^scaled_').hasMatch(stem);
  if (!meaningless) return original;
  return 'IMG_$stamp${count > 1 ? '_${index + 1}' : ''}$ext';
}

String _stamp(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}${two(t.month)}${two(t.day)}_${two(t.hour)}${two(t.minute)}${two(t.second)}';
}

// ── 从电脑收照片 ──────────────────────────────────────────────────────────

/// 收到的文件存哪：照片视频进相册，别的进"文件"App。测试时可以换掉
abstract class PhoneSaver {
  /// 返回存到了哪（给用户看）
  Future<String> save(File file, RemoteFile info);
}

class DevicePhoneSaver implements PhoneSaver {
  const DevicePhoneSaver();

  @override
  Future<String> save(File file, RemoteFile info) async {
    if (info.isImage || info.isVideo) {
      try {
        if (info.isImage) {
          await Gal.putImage(file.path);
        } else {
          await Gal.putVideo(file.path);
        }
        return '相册';
      } on GalException catch (e) {
        if (e.type == GalExceptionType.permissionDenied) {
          throw ApiException('没有存照片的权限：请到 设置 → StableConnect → 照片 里打开');
        }
        if (e.type == GalExceptionType.notEnoughSpace) throw ApiException('手机空间不够了');
        if (e.type != GalExceptionType.notSupportedFormat) throw ApiException('存进相册失败：${e.type.name}');
        // 相册不认的格式：当普通文件存
      }
    }
    final docs = await getApplicationDocumentsDirectory();
    var target = File('${docs.path}/${info.name}');
    for (var i = 2; await target.exists(); i++) {
      final dot = info.name.lastIndexOf('.');
      final stem = dot > 0 ? info.name.substring(0, dot) : info.name;
      final ext = dot > 0 ? info.name.substring(dot) : '';
      target = File('${docs.path}/$stem ($i)$ext');
    }
    await file.copy(target.path);
    return '“文件”App';
  }
}

class ReceiveScreen extends StatefulWidget {
  const ReceiveScreen({super.key, required this.api, this.saver = const DevicePhoneSaver()});

  final RemoteApi api;
  final PhoneSaver saver;

  @override
  State<ReceiveScreen> createState() => _ReceiveScreenState();
}

class _ReceiveScreenState extends State<ReceiveScreen> {
  List<RemoteFile>? _files;
  String? _error;
  bool _deleteAfter = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final files = await widget.api.outbox();
      if (mounted) {
        setState(() {
          _files = files;
          _error = null;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _receive(List<RemoteFile> files) async {
    if (files.isEmpty) return;
    final total = files.fold(0, (a, f) => a + f.size);
    final temp = await Directory.systemTemp.createTemp('sc-receive');
    final done = <RemoteFile>[];
    final places = <String>{};
    String? problem;
    if (!mounted) return;
    try {
      await runWithProgress<void>(
        context,
        title: '正在从电脑收',
        work: (progress, cancel) async {
          var before = 0;
          for (var i = 0; i < files.length; i++) {
            final f = files[i];
            final local = File('${temp.path}/${f.name}');
            await widget.api.downloadFile(
              f.name,
              local,
              cancel: cancel,
              onProgress: (got, _) => progress.value = TransferProgress(i, files.length, before + got, total, f.name),
            );
            places.add(await widget.saver.save(local, f));
            unawaited(local.delete().then((_) {}, onError: (_) {}));
            if (_deleteAfter) await widget.api.deleteFromOutbox(f.name);
            done.add(f);
            before += f.size;
          }
        },
      );
    } on ApiException catch (e) {
      problem = e.message;
    } finally {
      unawaited(temp.delete(recursive: true).then((_) {}, onError: (_) {}));
    }
    if (!mounted) return;
    if (_deleteAfter) setState(() => _files = [...?_files?.where((f) => !done.contains(f))]);
    final where = places.join('和');
    final text = problem == null
        ? '已存好 ${done.length} 个（$where）'
        : done.isEmpty
        ? problem
        : '存好了 ${done.length} 个（$where），剩下的没收：$problem';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), backgroundColor: problem != null ? Theme.of(context).colorScheme.error : null),
    );
  }

  @override
  Widget build(BuildContext context) {
    final files = _files;
    return Scaffold(
      appBar: AppBar(
        title: const Text('从电脑收照片'),
        actions: [IconButton(tooltip: '刷新', icon: const Icon(Icons.refresh), onPressed: _load)],
      ),
      body: _error != null && files == null
          ? _Message(icon: Icons.cloud_off, text: _error!, action: ('重试', _load))
          : files == null
          ? const Center(child: CircularProgressIndicator())
          : files.isEmpty
          ? const _Message(
              icon: Icons.photo_library_outlined,
              text:
                  '电脑上还没有要发给手机的文件。\n\n'
                  '在电脑上点托盘里的 StableConnect 图标打开界面编辑器，点左上角 ≡，'
                  '把照片、视频拖进去（或点“选择文件”）。\n\n'
                  '也可以直接放进电脑的 图片\\StableConnect\\发到手机 文件夹。',
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                children: [
                  for (final f in files)
                    ListTile(
                      key: ValueKey('remote-${f.name}'),
                      leading: Icon(
                        f.isImage
                            ? Icons.image_outlined
                            : f.isVideo
                            ? Icons.movie_outlined
                            : Icons.insert_drive_file_outlined,
                      ),
                      title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text('${formatSize(f.size)} · ${_when(f.time)}'),
                      trailing: IconButton(
                        tooltip: '存到手机',
                        icon: const Icon(Icons.download),
                        onPressed: () => _receive([f]),
                      ),
                    ),
                ],
              ),
            ),
      bottomNavigationBar: files == null || files.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SwitchListTile(
                      key: const ValueKey('delete-after'),
                      contentPadding: EdgeInsets.zero,
                      title: const Text('存好后从电脑上删掉'),
                      value: _deleteAfter,
                      onChanged: (v) => setState(() => _deleteAfter = v),
                    ),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        key: const ValueKey('receive-all'),
                        icon: const Icon(Icons.download),
                        label: Text('全部存到手机（${files.length} 个，${formatSize(files.fold(0, (a, f) => a + f.size))}）'),
                        onPressed: () => _receive(files),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  static String _when(DateTime t) {
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final time = '${two(t.hour)}:${two(t.minute)}';
    if (t.year == now.year && t.month == now.month && t.day == now.day) return '今天 $time';
    return '${t.month}月${t.day}日 $time';
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text, this.action});
  final IconData icon;
  final String text;
  final (String, VoidCallback)? action;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 48, color: Theme.of(context).colorScheme.outline),
          const SizedBox(height: 16),
          Text(text, textAlign: TextAlign.center),
          if (action != null) ...[
            const SizedBox(height: 16),
            FilledButton.tonal(onPressed: action!.$2, child: Text(action!.$1)),
          ],
        ],
      ),
    ),
  );
}
