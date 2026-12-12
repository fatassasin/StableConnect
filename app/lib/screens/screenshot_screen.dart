import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../api.dart';

/// 看电脑截图：双指缩放、拖动；右上角切换清晰度并刷新。
class ScreenshotScreen extends StatefulWidget {
  const ScreenshotScreen({super.key, required this.api});

  final RemoteApi api;

  @override
  State<ScreenshotScreen> createState() => _ScreenshotScreenState();
}

class _ScreenshotScreenState extends State<ScreenshotScreen> {
  Uint8List? _image;
  String? _error;
  bool _loading = false;
  bool _hd = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final bytes = _hd
          ? await widget.api.screenshot(scale: 1.0, quality: 85)
          : await widget.api.screenshot(scale: 0.5, quality: 70);
      if (mounted) setState(() => _image = bytes);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('电脑屏幕'),
        actions: [
          TextButton(
            onPressed: _loading
                ? null
                : () {
                    setState(() => _hd = !_hd);
                    _load();
                  },
            child: Text(_hd ? '高清' : '快速', style: const TextStyle(color: Colors.white)),
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : _load,
          ),
        ],
      ),
      body: Stack(
        children: [
          if (_image != null)
            Positioned.fill(
              child: InteractiveViewer(
                maxScale: 8,
                child: Center(child: Image.memory(_image!, gaplessPlayback: true)),
              ),
            ),
          if (_error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(_error!,
                    textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
              ),
            ),
          if (_loading) const Center(child: CircularProgressIndicator()),
        ],
      ),
    );
  }
}
