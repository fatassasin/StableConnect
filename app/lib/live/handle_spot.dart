import 'dart:math';

import 'package:flutter/widgets.dart';

/// 工具栏收起后"三个点"的中心放在哪。[fx]、[fy] 是 0–1（左→右、上→下，按整块屏幕算，不是安全区）。
/// 能一直贴到屏幕最上、最下边，只避开看不见或点不到的地方：刘海 / 灵动岛、屏幕圆角、底部横条。
/// [dots] 是三个点看得见的大小
Offset handleSpot({
  required Size screen,
  required EdgeInsets safe,
  required Size dots,
  required double fx,
  required double fy,
}) {
  const edge = 10.0;
  final halfW = dots.width / 2, halfH = dots.height / 2;
  final minX = edge + halfW, maxX = max(minX, screen.width - edge - halfW);
  final minY = edge + halfH, maxY = max(minY, screen.height - edge - halfH);
  var x = minX + (maxX - minX) * fx.clamp(0.0, 1.0);
  var y = minY + (maxY - minY) * fy.clamp(0.0, 1.0);

  final side = max(safe.left, safe.right);
  final phone = screen.shortestSide < 600;
  final notch = phone && max(safe.top, side) > 40;

  if (notch) {
    // 灵动岛宽 126、下沿 48；老款刘海更宽（最宽 209）但浅一些。不知道是哪种，按安全区高度分
    final island = max(safe.top, side) >= 54;
    final half = (island ? 63.0 : 105.0) + 6, depth = (island ? 48.0 : 34.0) + 6;
    if (safe.top > 40) {
      if ((x - screen.width / 2).abs() < half + halfW) y = max(y, depth + halfH);
    } else if ((y - screen.height / 2).abs() < half + halfH) {
      // 横着拿：不知道刘海朝哪边，两边都让开
      x = x.clamp(min(depth + halfW, screen.width / 2), max(screen.width - depth - halfW, screen.width / 2));
    }
  }
  // 底部横条（回主屏的那根）：点别压在它上面
  if (safe.bottom > 0 && (x - screen.width / 2).abs() < min(screen.width * 0.2, 160) + halfW) {
    y = min(y, max(minY, screen.height - 20 - halfH));
  }

  // 屏幕圆角：越靠上下边，左右让得越多
  final radius = notch ? 52.0 : (safe == EdgeInsets.zero ? 0.0 : 20.0);
  final intoCorner = radius - (min(y, screen.height - y) - halfH);
  if (intoCorner > 0) {
    final inset = radius - sqrt(max(0.0, radius * radius - intoCorner * intoCorner)) + halfW;
    if (inset < screen.width / 2) x = x.clamp(max(minX, inset), min(maxX, screen.width - inset));
  }
  return Offset(x, y);
}
