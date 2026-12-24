import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:gal/gal.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import '../api.dart';
import '../ui/mascot.dart';
import '../ui/neu.dart';
import '../ui/reach_icons.dart';
import '../ui/toast.dart';

// ═══════════════════════════════════════════════════════════════════════════
// 手机 ↔ 电脑传照片和视频
//   "照片传到电脑"：从相簿里选（可以多选），传到电脑的 图片\StableConnect\来自手机
//   "从电脑收照片"：界面编辑器左上角 ≡ 里拖进去的文件（电脑上不复制，只记下位置），
//                  照片和视频存进手机相册，别的文件存进"文件"App → 我的 iPhone → Reach。
//                  打开"自动存进相册"后，App 开着时电脑发来的照片视频不用点就存好
// ═══════════════════════════════════════════════════════════════════════════

/// 进度：已完成 / 总共（字节），第几个 / 一共几个
class TransferProgress {
  const TransferProgress(this.index, this.count, this.done, this.total, this.name);
  final int index, count, done, total;
  final String name;
  double? get fraction => total > 0 ? done / total : null;
}

/// 炭灰色进度条，共享菜单里的发送界面（ShareViewController.swift）也是这几个颜色。value = null：还不知道多少，来回滑
class TransferBar extends StatelessWidget {
  const TransferBar(this.value, {super.key});
  final double? value;

  @override
  Widget build(BuildContext context) => LinearProgressIndicator(
    key: const ValueKey('transfer-progress'),
    value: value,
    minHeight: 6,
    borderRadius: BorderRadius.circular(3),
    color: Neu.light ? const Color(0xFF3A3A3F) : const Color(0xFF6E6F77),
    backgroundColor: Neu.light ? const Color(0xFFD2D2D6) : const Color(0xFF101114),
  );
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
                TransferBar(p?.fraction),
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
  return _uploadToPc(context, api, [
    for (var i = 0; i < picked.length; i++) (File(picked[i].path), uploadName(picked[i].name, stamp, i, picked.length)),
  ]);
}

/// 从"文件"App 选任意文件传到电脑。返回给用户看的结果（null = 没选）
Future<String?> sendFilesToPc(BuildContext context, RemoteApi api) async {
  final List<XFile> picked;
  try {
    picked = await openFiles();
  } catch (e) {
    return '打不开文件选择：$e';
  }
  if (picked.isEmpty || !context.mounted) return null;
  return _uploadToPc(context, api, [for (final f in picked) (File(f.path), f.name)]);
}

Future<String?> _uploadToPc(BuildContext context, RemoteApi api, List<(File, String)> files) async {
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
          throw ApiException('没有存照片的权限：请到 设置 → Reach → 照片 里打开');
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

/// 从电脑收一个文件：下载 → 存进相册（或"文件"App）→ 从电脑的待发列表里去掉。
/// 自动存和手动存用同一个，正在存的不会被另一边再存一遍
class PcReceiver {
  PcReceiver(this.api, {this.saver = const DevicePhoneSaver()});

  final RemoteApi api;
  final PhoneSaver saver;

  static final _busy = <String>{};

  /// 这个文件是不是正在被存
  static bool isBusy(RemoteFile f) => _busy.contains(f.id);

  /// 返回存到了哪（给用户看）
  Future<String> receive(RemoteFile f, {void Function(int got, int total)? onProgress, Future<void>? cancel}) async {
    if (!_busy.add(f.id)) throw ApiException('${f.name} 正在存');
    final temp = await Directory.systemTemp.createTemp('sc-receive');
    try {
      final local = File('${temp.path}/${f.name}');
      await api.downloadFile(f, local, cancel: cancel, onProgress: onProgress);
      final where = await saver.save(local, f);
      await api.removeFromOutbox(f);
      return where;
    } finally {
      _busy.remove(f.id);
      unawaited(temp.delete(recursive: true).then((_) {}, onError: (_) {}));
    }
  }

  /// 自动存：把电脑发来的照片视频都存进相册（别的文件留着手动存）。返回存了几个，出错时带原因
  Future<(int, String?)> receiveAllMedia() async {
    final files = [
      for (final f in await api.outbox())
        if (f.isMedia && !isBusy(f)) f,
    ];
    var count = 0;
    for (final f in files) {
      try {
        await receive(f);
        count++;
      } on ApiException catch (e) {
        return (count, e.message);
      }
    }
    return (count, null);
  }
}

/// 预览图从哪来（测试时换掉）。size = 最长边像素
typedef ThumbnailFor = ImageProvider? Function(RemoteFile f, int size);

ImageProvider? _networkThumbnail(RemoteApi api, RemoteFile f, int size) =>
    f.isMedia ? NetworkImage(api.thumbnailUri(f, size).toString(), headers: api.authHeaders) : null;

class ReceiveScreen extends StatefulWidget {
  const ReceiveScreen({
    super.key,
    required this.api,
    this.saver = const DevicePhoneSaver(),
    this.autoSave,
    this.thumbnail,
    this.refreshEvery = const Duration(seconds: 5),
    this.embedded = false,
  });

  final RemoteApi api;
  final PhoneSaver saver;

  /// 放在主界面的"照片"页里（外面已经有背景和底部按钮）；false = 单独一页
  final bool embedded;

  /// "自动存进相册"开关（主页管着它；null = 不显示开关）
  final ValueNotifier<bool>? autoSave;

  final ThumbnailFor? thumbnail;
  final Duration refreshEvery;

  @override
  State<ReceiveScreen> createState() => _ReceiveScreenState();
}

class _ReceiveScreenState extends State<ReceiveScreen> {
  List<RemoteFile>? _files;
  String? _error;
  Timer? _refresh;
  late final _receiver = PcReceiver(widget.api, saver: widget.saver);

  ImageProvider? _thumb(RemoteFile f, int size) =>
      (widget.thumbnail ?? (f, size) => _networkThumbnail(widget.api, f, size))(f, size);

  @override
  void initState() {
    super.initState();
    _load();
    // 电脑上又加了、或者自动存走了，列表跟着变
    _refresh = Timer.periodic(widget.refreshEvery, (_) => _load());
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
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

  /// 存到手机（带进度框）。返回存好的
  Future<List<RemoteFile>> _receive(List<RemoteFile> files) async {
    final done = <RemoteFile>[];
    if (files.isEmpty) return done;
    final total = files.fold(0, (a, f) => a + f.size);
    final places = <String>{};
    String? problem;
    try {
      await runWithProgress<void>(
        context,
        title: '正在从电脑收',
        work: (progress, cancel) async {
          var before = 0;
          for (var i = 0; i < files.length; i++) {
            final f = files[i];
            places.add(
              await _receiver.receive(
                f,
                cancel: cancel,
                onProgress: (got, _) => progress.value = TransferProgress(i, files.length, before + got, total, f.name),
              ),
            );
            done.add(f);
            before += f.size;
          }
        },
      );
    } on ApiException catch (e) {
      problem = e.message;
    }
    if (!mounted) return done;
    setState(() => _files = [...?_files?.where((f) => !done.contains(f))]);
    final where = places.join('和');
    final text = problem == null
        ? '已存好 ${done.length} 个（$where）'
        : done.isEmpty
        ? problem
        : '存好了 ${done.length} 个（$where），剩下的没收：$problem';
    ReachToast.show(
      context,
      text,
      subtitle: problem == null ? '来自电脑 · 刚刚' : null,
      kind: problem == null ? ToastKind.success : ToastKind.error,
    );
    return done;
  }

  Future<void> _remove(RemoteFile f) async {
    try {
      await widget.api.removeFromOutbox(f);
      if (mounted) setState(() => _files = [...?_files?.where((x) => x != f)]);
    } on ApiException catch (e) {
      if (mounted) ReachToast.show(context, e.message, kind: ToastKind.error);
    }
  }

  Future<void> _openPreview(int index) async {
    final files = _files;
    if (files == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PreviewScreen(
          api: widget.api,
          files: files,
          initial: index,
          thumbnail: _thumb,
          onSave: (f) async => (await _receive([f])).isNotEmpty,
          onRemove: (f) async {
            await _remove(f);
            return true;
          },
        ),
      ),
    );
  }

  Future<void> _send(Future<String?> Function() pick) async {
    final result = await pick();
    if (result == null || !mounted) return;
    final ok = result.startsWith('已传');
    ReachToast.show(context, result, kind: ok ? ToastKind.success : ToastKind.error);
  }

  @override
  Widget build(BuildContext context) {
    final files = _files;
    final autoSave = widget.autoSave;
    final size = formatSize(files?.fold<int>(0, (a, f) => a + f.size) ?? 0);
    final body = RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(22, 12, 22, 24),
        children: [
          Row(
            children: [
              Expanded(child: Text('照片', style: Neu.title)),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _load,
                child: Padding(
                  padding: EdgeInsets.all(8),
                  child: ReachIcon('refresh', size: 20, color: Neu.sub),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text('传到电脑', style: Neu.label),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _SendTile(
                  key: const ValueKey('send-photos'),
                  icon: 'photoup',
                  title: '从相册选',
                  subtitle: '照片 · 视频',
                  onTap: () => _send(() => sendPhotosToPc(context, widget.api)),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: _SendTile(
                  key: const ValueKey('send-files'),
                  icon: 'file',
                  title: '从文件选',
                  subtitle: '任何文件',
                  onTap: () => _send(() => sendFilesToPc(context, widget.api)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          Row(
            children: [
              Expanded(
                child: Text(files == null || files.isEmpty ? '电脑发来的' : '电脑发来的 · ${files.length} 个', style: Neu.label),
              ),
              if (autoSave != null) ...[
                Text('自动存相册', style: Neu.label),
                const SizedBox(width: 10),
                ValueListenableBuilder(
                  valueListenable: autoSave,
                  builder: (context, on, _) =>
                      NeuToggle(key: const ValueKey('auto-save'), value: on, onChanged: (v) => autoSave.value = v),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          if (_error != null && files == null)
            _Message(icon: Icons.cloud_off_rounded, text: _error!, action: ('重试', _load))
          else if (files == null)
            Padding(
              padding: EdgeInsets.all(40),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2, color: Neu.sub)),
            )
          else if (files.isEmpty)
            const _EmptyFrame()
          else ...[
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              padding: EdgeInsets.zero,
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 130,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
              ),
              itemCount: files.length,
              itemBuilder: (context, i) => _Tile(
                key: ValueKey('remote-${files[i].name}'),
                file: files[i],
                image: _thumb(files[i], 300),
                onTap: () => _openPreview(i),
              ),
            ),
            const SizedBox(height: 20),
            NeuButton(
              key: const ValueKey('receive-all'),
              onTap: () => _receive(files),
              height: 54,
              radius: 27,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ReachIcon('down', size: 20, color: Neu.strong),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      '全部存到手机（${files.length} 个，$size）',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Neu.strong),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
    if (widget.embedded) return body;
    return NeuPage(child: SafeArea(child: body));
  }
}

/// "从相册选""从文件选"
class _SendTile extends StatelessWidget {
  const _SendTile({super.key, required this.icon, required this.title, required this.subtitle, required this.onTap});

  final String icon, title, subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => NeuButton(
    onTap: onTap,
    height: 104,
    padding: const EdgeInsets.fromLTRB(16, 16, 12, 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ReachIcon(icon, size: 24, color: Neu.strong),
        const Spacer(),
        Text(
          title,
          style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: Neu.strong),
        ),
        const SizedBox(height: 2),
        Text(subtitle, style: TextStyle(fontSize: 11.5, color: Neu.sub)),
      ],
    ),
  );
}

/// 电脑还没发来照片：空相框（开着吉祥物时，吉祥物扒在相框上沿往外看）
class _EmptyFrame extends StatelessWidget {
  const _EmptyFrame();

  @override
  Widget build(BuildContext context) => NeuBox(
    style: NeuStyle.inset,
    radius: 24,
    padding: const EdgeInsets.fromLTRB(24, 36, 24, 36),
    child: Column(
      children: [
        ValueListenableBuilder(
          valueListenable: Mascot.enabled,
          builder: (context, on, _) => on
              ? Mascot(MascotPose.photo, width: 150, height: 146, line: Neu.insetColor)
              : const SizedBox(width: 110, height: 72, child: CustomPaint(painter: _FramePainter())),
        ),
        const SizedBox(height: 18),
        Text(
          '电脑还没发来照片',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Neu.strong),
        ),
        const SizedBox(height: 6),
        Text(
          '在电脑上点托盘里的图标打开界面编辑器，点左上角 ≡，把照片、视频拖进去，就会显示在这里',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: Neu.sub, height: 1.5),
        ),
      ],
    ),
  );
}

/// 空相框：圆角框 + 山 + 太阳（和吉祥物那张图里的相框一样）
class _FramePainter extends CustomPainter {
  const _FramePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 356;
    canvas.scale(k);
    final p = Paint()
      ..color = const Color(0xFF9B9CA4)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5 / k * 0.45
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawRRect(RRect.fromLTRBR(0, 0, 356, 232, const Radius.circular(18)), p);
    canvas.drawPath(
      Path()
        ..moveTo(60, 196)
        ..lineTo(128, 128)
        ..lineTo(184, 184)
        ..lineTo(220, 150)
        ..lineTo(284, 196),
      p,
    );
    canvas.drawCircle(const Offset(246, 76), 18, p);
  }

  @override
  bool shouldRepaint(_FramePainter old) => false;
}

String _when(DateTime t) {
  final now = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  final time = '${two(t.hour)}:${two(t.minute)}';
  if (t.year == now.year && t.month == now.month && t.day == now.day) return '今天 $time';
  return '${t.month}月${t.day}日 $time';
}

IconData _iconFor(RemoteFile f) => f.isImage
    ? Icons.image_outlined
    : f.isVideo
    ? Icons.movie_outlined
    : Icons.insert_drive_file_outlined;

/// 网格里的一格：预览小图；视频右下角有个播放标；别的文件显示图标和文件名
class _Tile extends StatelessWidget {
  const _Tile({super.key, required this.file, required this.image, required this.onTap});
  final RemoteFile file;
  final ImageProvider? image;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fallback = Container(
      color: scheme.surfaceContainerHighest,
      padding: const EdgeInsets.all(6),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(_iconFor(file), size: 32, color: scheme.onSurfaceVariant),
          const SizedBox(height: 4),
          Text(
            file.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.labelSmall,
          ),
        ],
      ),
    );
    return Semantics(
      button: true,
      label: file.name,
      child: GestureDetector(
        onTap: onTap,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (image case final img?)
                Image(
                  image: img,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => fallback,
                  frameBuilder: (_, child, frame, sync) =>
                      frame == null && !sync ? Container(color: scheme.surfaceContainerHighest) : child,
                )
              else
                fallback,
              if (file.isVideo)
                const Positioned(
                  right: 4,
                  bottom: 4,
                  child: Icon(Icons.play_circle_fill, color: Colors.white, shadows: [Shadow(blurRadius: 4)]),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 点开一格：大图（两指放大）、视频直接播、左右滑看上一个下一个；下面"存到手机""不要了"
class PreviewScreen extends StatefulWidget {
  const PreviewScreen({
    super.key,
    required this.api,
    required this.files,
    required this.initial,
    required this.thumbnail,
    required this.onSave,
    required this.onRemove,
  });

  final RemoteApi api;
  final List<RemoteFile> files;
  final int initial;
  final ImageProvider? Function(RemoteFile f, int size) thumbnail;

  /// 返回 true = 处理好了，从预览里拿掉
  final Future<bool> Function(RemoteFile f) onSave, onRemove;

  @override
  State<PreviewScreen> createState() => _PreviewScreenState();
}

class _PreviewScreenState extends State<PreviewScreen> {
  late final List<RemoteFile> _files = [...widget.files];
  late int _index = widget.initial.clamp(0, _files.length - 1);
  late final _pages = PageController(initialPage: _index);
  bool _busy = false;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  Future<void> _act(Future<bool> Function(RemoteFile f) action) async {
    if (_busy || _files.isEmpty) return;
    final f = _files[_index];
    setState(() => _busy = true);
    final gone = await action(f);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (gone) {
        _files.remove(f);
        if (_index >= _files.length) _index = _files.length - 1;
      }
    });
    if (_files.isEmpty) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final f = _files.isEmpty ? null : _files[_index];
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: f == null
            ? null
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text(
                    '${_index + 1} / ${_files.length} · ${formatSize(f.size)} · ${_when(f.time)}',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white70),
                  ),
                ],
              ),
      ),
      body: PageView.builder(
        controller: _pages,
        itemCount: _files.length,
        onPageChanged: (i) => setState(() => _index = i),
        itemBuilder: (context, i) => _PreviewPage(
          key: ValueKey('preview-${_files[i].id}'),
          api: widget.api,
          file: _files[i],
          small: widget.thumbnail(_files[i], 300),
          large: widget.thumbnail(_files[i], 2048),
          active: i == _index,
        ),
      ),
      bottomNavigationBar: f == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Row(
                  children: [
                    TextButton.icon(
                      key: const ValueKey('preview-remove'),
                      style: TextButton.styleFrom(foregroundColor: Colors.white70),
                      onPressed: _busy ? null : () => _act(widget.onRemove),
                      icon: const Icon(Icons.close),
                      label: const Text('不要了'),
                    ),
                    const Spacer(),
                    FilledButton.icon(
                      key: const ValueKey('preview-save'),
                      onPressed: _busy ? null : () => _act(widget.onSave),
                      icon: const Icon(Icons.download),
                      label: Text(f.isMedia ? '存进相册' : '存到手机'),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

class _PreviewPage extends StatelessWidget {
  const _PreviewPage({
    super.key,
    required this.api,
    required this.file,
    required this.small,
    required this.large,
    required this.active,
  });

  final RemoteApi api;
  final RemoteFile file;
  final ImageProvider? small, large;
  final bool active;

  /// 手机上能直接播视频（电脑上的界面编辑器里只显示画面）
  static bool get canPlayVideo => Platform.isIOS || Platform.isAndroid || Platform.isMacOS;

  @override
  Widget build(BuildContext context) {
    final icon = Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(_iconFor(file), size: 72, color: Colors.white54),
          const SizedBox(height: 12),
          Text(file.isMedia ? '这个格式电脑上做不出预览图' : '这种文件没有预览', style: const TextStyle(color: Colors.white70)),
        ],
      ),
    );
    if (file.isVideo && canPlayVideo) {
      return active ? _VideoPreview(api: api, file: file, poster: large) : _still(large, small, icon);
    }
    final still = _still(large, small, icon);
    if (!file.isImage) return still;
    return InteractiveViewer(maxScale: 6, child: still);
  }

  /// 先显示小图（已经在列表里读过，马上就有），大图读好了盖上去
  static Widget _still(ImageProvider? large, ImageProvider? small, Widget fallback) {
    if (large == null) return fallback;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (small != null) Image(image: small, fit: BoxFit.contain, errorBuilder: (_, _, _) => fallback),
        Image(
          image: large,
          fit: BoxFit.contain,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
          frameBuilder: (_, child, frame, sync) =>
              frame == null && !sync ? const Center(child: CircularProgressIndicator()) : child,
        ),
      ],
    );
  }
}

/// 视频预览：直接从电脑边下边播（不用先存）
class _VideoPreview extends StatefulWidget {
  const _VideoPreview({required this.api, required this.file, required this.poster});
  final RemoteApi api;
  final RemoteFile file;
  final ImageProvider? poster;

  @override
  State<_VideoPreview> createState() => _VideoPreviewState();
}

class _VideoPreviewState extends State<_VideoPreview> {
  late final VideoPlayerController _video = VideoPlayerController.networkUrl(
    widget.api.fileUri(widget.file),
    httpHeaders: widget.api.authHeaders,
  );
  String? _error;

  @override
  void initState() {
    super.initState();
    _video.addListener(_changed);
    _video.initialize().then(
      (_) => _video.play(),
      onError: (Object e) {
        if (mounted) setState(() => _error = '播放不了：这个视频格式手机可能不支持，可以先存到手机再看');
      },
    );
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _video.removeListener(_changed);
    _video.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = _video.value;
    if (_error != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          _PreviewPage._still(widget.poster, null, const SizedBox.shrink()),
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                _error!,
                style: const TextStyle(color: Colors.white),
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ],
      );
    }
    if (!v.isInitialized) {
      return Stack(
        fit: StackFit.expand,
        children: [
          _PreviewPage._still(widget.poster, null, const SizedBox.shrink()),
          const Center(child: CircularProgressIndicator()),
        ],
      );
    }
    return GestureDetector(
      onTap: () => v.isPlaying ? _video.pause() : _video.play(),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: AspectRatio(aspectRatio: v.aspectRatio, child: VideoPlayer(_video)),
          ),
          if (!v.isPlaying) const Center(child: Icon(Icons.play_circle_fill, size: 72, color: Colors.white70)),
          Align(
            alignment: Alignment.bottomCenter,
            child: VideoProgressIndicator(_video, allowScrubbing: true, padding: const EdgeInsets.all(12)),
          ),
        ],
      ),
    );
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
