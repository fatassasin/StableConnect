import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

/// Reach 自己画的圆角线条图标（和 design/ui-*.html 里的一样，24×24）。
/// 线条两头、拐角都是圆的；实心的部分也描了一圈圆边。
class ReachIcon extends StatelessWidget {
  const ReachIcon(this.name, {super.key, this.size = 24, this.color});

  final String name;
  final double size;
  final Color? color;

  static const _paths = <String, String>{
    'live':
        '<path d="M20.5 11V7.5a3 3 0 00-3-3h-11a3 3 0 00-3 3v8a3 3 0 003 3H11"/><path d="M3.5 8.5h17"/>'
        '<path $_f d="M14 12.5l6.5 2.4-2.8 1.1-1.1 2.8z"/>',
    'chev': '<path d="M9.5 6.5L15 12l-5.5 5.5"/>',
    'voldown': '<path $_f d="M5.5 9.5h2.5l3.8-3v11l-3.8-3H5.5a1 1 0 01-1-1v-3a1 1 0 011-1z"/><path d="M15.5 12h4.5"/>',
    'volup':
        '<path $_f d="M5.5 9.5h2.5l3.8-3v11l-3.8-3H5.5a1 1 0 01-1-1v-3a1 1 0 011-1z"/>'
        '<path d="M15.5 12h4.5M17.75 9.75v4.5"/>',
    'prev': '<path stroke-width="2.4" d="M6.5 7v10"/><path $_f d="M17.5 7.2v9.6L10.2 12z"/>',
    'play': '<path $_f d="M8.5 6.5v11l8.8-5.5z"/>',
    'next': '<path stroke-width="2.4" d="M17.5 7v10"/><path $_f d="M6.5 7.2v9.6l7.3-4.8z"/>',
    'up': '<path d="M12 14V5M8 9l4-4 4 4"/><path d="M5 14v2.5A2.5 2.5 0 007.5 19h9a2.5 2.5 0 002.5-2.5V14"/>',
    'down': '<path d="M12 5v9M8 10l4 4 4-4"/><path d="M5 14v2.5A2.5 2.5 0 007.5 19h9a2.5 2.5 0 002.5-2.5V14"/>',
    'photoup':
        '<rect x="3.5" y="5" width="17" height="14" rx="3.5"/><path d="M4 16.5l4.5-4.5 4 4 2.5-2.5 4.5 4.5"/>'
        '<circle cx="15.5" cy="9.5" r="1.6"/>',
    'photos': '<rect x="7.5" y="3.5" width="13" height="13" rx="3"/><path d="M4 8v9.5A3 3 0 007 20.5h9"/>',
    'home': '<path d="M4.5 10.5L12 4.5l7.5 6V18a2 2 0 01-2 2h-3v-5h-5v5h-3a2 2 0 01-2-2z"/>',
    'tune': '<path d="M4 7h9M17 7h3M4 17h3M11 17h9"/><circle cx="15" cy="7" r="2"/><circle cx="9" cy="17" r="2"/>',
    'kbd':
        '<rect x="2.5" y="6" width="19" height="12" rx="3"/>'
        '<path d="M6.5 10h.01M10 10h.01M14 10h.01M17.5 10h.01M8 14h8"/>',
    'res': '<rect x="3" y="5" width="18" height="14" rx="3"/><path d="M7 11V9h2.5M17 13v2h-2.5"/>',
    'hq': '<path d="M4.5 16.5a8 8 0 1115 0"/><path d="M12 16l3.5-5"/><circle $_f cx="12" cy="16" r="1"/>',
    'full':
        '<path d="M4 9V6.5A2.5 2.5 0 016.5 4H9M15 4h2.5A2.5 2.5 0 0120 6.5V9M20 15v2.5a2.5 2.5 0 01-2.5 2.5H15'
        'M9 20H6.5A2.5 2.5 0 014 17.5V15"/>',
    'file':
        '<path d="M7 3.5h6.5l4.5 4.5v10a2.5 2.5 0 01-2.5 2.5h-8.5A2.5 2.5 0 014.5 18V6A2.5 2.5 0 017 3.5z"/>'
        '<path d="M13.5 3.5V8H18"/>',
    'refresh': '<path d="M19.5 12a7.5 7.5 0 11-2.2-5.3"/><path d="M19.5 4.5v4h-4"/>',
    'edit': '<path d="M4 4h6.5v6.5H4zM13.5 4H20v6.5h-6.5zM4 13.5h6.5V20H4z"/><path d="M16.75 13.5v6.5M13.5 16.75H20"/>',
    'check': '<path d="M5 12.5l4.5 4.5L19 7.5"/>',
  };

  static const _f = 'fill="currentColor" stroke-width="2.4"';

  static bool has(String name) => _paths.containsKey(name);

  @override
  Widget build(BuildContext context) {
    final c = color ?? IconTheme.of(context).color ?? Colors.white;
    final body = _paths[name] ?? _paths['chev']!;
    return SvgPicture.string(
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" '
      'stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">$body</svg>',
      width: size,
      height: size,
      theme: SvgTheme(currentColor: c),
    );
  }
}
