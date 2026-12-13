// Reach 吉祥物：照用户给的 4 张界面图描成矢量（纯白剪影 + 深色线条，无描边无阴影）
// 用法：<svg data-m="wave|peek|cheer|photo|sleep"></svg>，颜色用 CSS 变量 --mw（身体）、--ml（线条，和背景同色）
window.MASCOTS = (() => {
  const W = 'var(--mw, #f4f4f6)', L = 'var(--ml, #15161a)';
  const ln = (d, w) => `<path d="${d}" fill="none" stroke="${L}" stroke-width="${w}" stroke-linecap="round" stroke-linejoin="round"/>`;
  const star = (x, y, s) => `<path transform="translate(${x} ${y}) scale(${s})" d="M0-10C1.2-3 3-1.2 10 0C3 1.2 1.2 3 0 10C-1.2 3-3 1.2-10 0C-3-1.2-1.2-3 0-10Z" fill="${W}"/>`;
  return {
    // 打开 App：右手举起来挥，左手横在下面，三瓣小触手
    wave: {
      box: '0 0 505 490',
      svg: `<g fill="${W}">
        <ellipse cx="225" cy="190" rx="190" ry="152"/>
        <path d="M318 300C396 276 428 208 390 122" fill="none" stroke="${W}" stroke-width="72" stroke-linecap="round"/>
        <path d="M40 290L380 296L360 420L92 420Z"/><circle cx="352" cy="330" r="44"/>
        <circle cx="64" cy="326" r="44"/>
        <circle cx="128" cy="410" r="44"/><circle cx="222" cy="422" r="50"/><circle cx="322" cy="404" r="48"/>
      </g>` +
        ln('M375 108C382 190 360 262 292 290', 10) +
        ln('M62 278C95 284 115 318 190 326C222 328 248 322 266 314', 10) +
        ln('M112 202q37-44 74 0M243 202q37-44 74 0', 14) +
        `<path d="M402 62q30 12 40 45M432 22q55 25 55 85" fill="none" stroke="${W}" stroke-width="15" stroke-linecap="round"/>`,
    },
    // 主页：趴在实时画面卡片上沿，半个头 + 两只手（手的中心在卡片边上，y=100）
    peek: {
      box: '0 18 200 102',
      svg: `<g fill="${W}"><path d="M28 100A72 76 0 0 1 172 100Z"/><circle cx="24" cy="100" r="18"/><circle cx="176" cy="100" r="18"/></g>` +
        ln('M64 72q12-14 24 0M112 72q12-14 24 0', 7),
    },
    // 存好了：两手举起来欢呼，旁边几颗星
    cheer: {
      box: '0 18 200 186',
      svg: `<g fill="${W}">
        <circle cx="100" cy="88" r="58"/><rect x="42" y="88" width="116" height="66"/>
        <circle cx="60" cy="152" r="21"/><circle cx="86" cy="164" r="22"/><circle cx="114" cy="164" r="22"/><circle cx="140" cy="152" r="21"/>
        <path d="M52 132C30 136 18 124 18 104M148 132C170 136 182 124 182 104" fill="none" stroke="${W}" stroke-width="30" stroke-linecap="round"/>
      </g>` +
        ln('M42 117h14M144 117h14', 5) + ln('M68 96q11-13 22 0M110 96q11-13 22 0', 6) +
        star(22, 60, 1.1) + star(178, 36, 1.6) + star(156, 52, .8) + star(166, 76, .8),
    },
    // 照片空：圆脑袋、两颗黑眼睛，扒在空相框上沿往外看
    photo: {
      box: '0 10 404 392',
      svg: `<g fill="${W}">
        <ellipse cx="190" cy="108" rx="92" ry="88"/>
        <circle cx="148" cy="182" r="20"/><circle cx="180" cy="190" r="20"/><circle cx="212" cy="190" r="20"/><circle cx="242" cy="184" r="20"/>
        <circle cx="270" cy="168" r="22"/><circle cx="286" cy="146" r="17"/>
      </g>` +
        `<ellipse cx="172" cy="148" rx="9" ry="13" fill="${L}"/><ellipse cx="216" cy="148" rx="9" ry="13" fill="${L}"/>` +
        `<g fill="none" stroke="var(--mf, #9b9ca4)" stroke-width="5" stroke-linecap="round" stroke-linejoin="round">
          <rect x="24" y="214" width="356" height="176" rx="14"/>
          <path d="M92 362l60-62 50 52 32-30 52 40"/><circle cx="258" cy="272" r="15"/>
        </g>` +
        `<g fill="${W}"><circle cx="130" cy="210" r="21"/><circle cx="280" cy="210" r="21"/></g>`,
    },
    // 连不上：趴在自己手臂上睡着，飘 z
    sleep: {
      box: '0 30 480 390',
      svg: `<g fill="var(--ms, #c9cad3)">
        <path d="M52 345C48 222 128 142 224 142C322 142 392 214 390 330V350H52Z"/>
        <rect x="16" y="312" width="196" height="92" rx="46"/>
      </g>` +
        ln('M40 330C92 306 150 312 196 334', 10) +
        `<rect x="146" y="334" width="258" height="78" rx="39" fill="var(--ms, #c9cad3)" stroke="${L}" stroke-width="10"/>` +
        ln('M118 274q22 22 44 0M228 274q22 22 44 0', 9) +
        `<g fill="var(--ms, #c9cad3)" style="font:900 84px 'Segoe UI',-apple-system,sans-serif"><text x="336" y="118">Z</text><text x="404" y="70">Z</text></g>`,
    },
  };
})();
window.drawMascots = (root = document) => root.querySelectorAll('svg[data-m]').forEach(s => {
  const m = MASCOTS[s.dataset.m];
  s.setAttribute('viewBox', m.box);
  s.innerHTML = m.svg;
});
