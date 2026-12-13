import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:photo_manager/photo_manager.dart';

import 'api.dart';
import 'ui/neu.dart';
import 'settings.dart';

// ═══════════════════════════════════════════════════════════════════════════
// 新拍的照片自动传到电脑（测试用功能）
//   iPhone 不让 App 在后台一直盯着相册，所以做法是：每次打开 Reach（或从后台切回来），
//   把上次传完以后新拍的照片、视频传到电脑"手机传来的"文件夹。
//   打开开关的那一刻算起点：以前的照片不会传。要读整个相册，所以要给"完全访问"权限。
// ═══════════════════════════════════════════════════════════════════════════

/// 相册里的一个新照片 / 视频
class NewPhoto {
  const NewPhoto({required this.taken, required this.load});

  /// 拍摄时间
  final DateTime taken;

  /// 读出原文件和文件名（比如 IMG_1234.HEIC）。null = 读不到（比如只在 iCloud 里、还没下载到手机）
  final Future<(File, String)?> Function() load;
}

/// 相册（测试时换掉）
abstract class PhotoSource {
  /// 问用户要读相册的权限：'full' / 'limited'（只给了部分照片）/ 'denied'
  Future<String> requestAccess();

  /// after 以后拍的，从早到晚，最多 limit 个
  Future<List<NewPhoto>> takenAfter(DateTime after, {int limit = 200});
}

class DevicePhotoSource implements PhotoSource {
  const DevicePhotoSource();

  @override
  Future<String> requestAccess() async {
    final state = await PhotoManager.requestPermissionExtend();
    return switch (state) {
      PermissionState.authorized => 'full',
      PermissionState.limited => 'limited',
      _ => 'denied',
    };
  }

  @override
  Future<List<NewPhoto>> takenAfter(DateTime after, {int limit = 200}) async {
    final filter = FilterOptionGroup(
      createTimeCond: DateTimeCond(min: after.add(const Duration(seconds: 1)), max: DateTime.now()),
      orders: [const OrderOption(type: OrderOptionType.createDate, asc: true)],
    );
    final count = await PhotoManager.getAssetCount(filterOption: filter);
    if (count == 0) return const [];
    final assets = await PhotoManager.getAssetListRange(
      start: 0,
      end: count < limit ? count : limit,
      filterOption: filter,
    );
    return [
      for (final a in assets)
        if (a.createDateTime.isAfter(after))
          NewPhoto(
            taken: a.createDateTime,
            load: () async {
              final file = await a.loadFile(isOrigin: true);
              if (file == null) return null;
              final title = await a.titleAsync;
              return (file, title.isEmpty ? file.uri.pathSegments.last : title);
            },
          ),
    ];
  }
}

/// 开关和"传到哪一张了"都存在手机上
class PhotoSync {
  PhotoSync({this.source = const DevicePhotoSource()});

  final PhotoSource source;

  /// 只在手机上有用（电脑上的界面编辑器没有相册）
  static bool get supported => Platform.isIOS || Platform.isAndroid;

  static bool _running = false;

  Future<bool> get enabled async => await SettingsStore.loadPhotoSyncSince() != null;

  /// 打开：问权限，起点 = 现在。返回给用户看的话；null = 打开了、一切正常
  Future<String?> enable() async {
    final access = await source.requestAccess();
    if (access == 'denied') {
      return '没有读相册的权限：请到 设置 → Reach → 照片 里选“完全访问”';
    }
    await SettingsStore.savePhotoSyncSince(DateTime.now());
    return access == 'limited' ? '已打开。不过你只允许了部分照片，新拍的可能看不到：请到 设置 → Reach → 照片 里选“完全访问”' : null;
  }

  Future<void> disable() => SettingsStore.savePhotoSyncSince(null);

  /// 把上次以后新拍的传到电脑。返回传了几个、出错原因（没打开 / 没有新的 = (0, null)）
  Future<(int, String?)> run(RemoteApi api) async {
    if (_running) return (0, null);
    final since = await SettingsStore.loadPhotoSyncSince();
    if (since == null) return (0, null);
    _running = true;
    var count = 0;
    try {
      for (final p in await source.takenAfter(since)) {
        final loaded = await p.load();
        if (loaded != null) {
          final (file, name) = loaded;
          await api.uploadFile(file, name: name);
          count++;
        }
        // 一个一个往前记：中途断了，下次从断的地方接着传
        await SettingsStore.savePhotoSyncSince(p.taken);
      }
      return (count, null);
    } on ApiException catch (e) {
      return (count, e.message);
    } on Exception catch (e) {
      return (count, '读相册出错：$e');
    } finally {
      _running = false;
    }
  }
}

/// 设置页里的开关
class PhotoSyncTile extends StatefulWidget {
  const PhotoSyncTile({super.key, this.sync});

  final PhotoSync? sync;

  @override
  State<PhotoSyncTile> createState() => _PhotoSyncTileState();
}

class _PhotoSyncTileState extends State<PhotoSyncTile> {
  late final _sync = widget.sync ?? PhotoSync();
  bool? _on;
  String? _note;

  @override
  void initState() {
    super.initState();
    _sync.enabled.then((v) {
      if (mounted) setState(() => _on = v);
    });
  }

  Future<void> _set(bool on) async {
    String? note;
    if (on) {
      note = await _sync.enable();
      on = await _sync.enabled;
    } else {
      await _sync.disable();
    }
    if (mounted) {
      setState(() {
        _on = on;
        _note = note;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      NeuRow(
        title: '新拍的照片自动传到电脑',
        subtitle: '测试功能。每次打开 Reach 时，把上次以后新拍的照片、视频传到电脑（从打开开关这一刻算起）',
        trailing: NeuToggle(
          key: const ValueKey('photo-sync'),
          value: _on ?? false,
          onChanged: _on == null ? null : _set,
        ),
      ),
      if (_note != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(_note!, style: const TextStyle(fontSize: 12, color: Neu.red)),
        ),
    ],
  );
}
