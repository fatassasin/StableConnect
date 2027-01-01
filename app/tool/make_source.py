"""生成 AltStore 的"来源"（source.json）：打包流程里用，信息都从安装包和权限文件里读，和安装包不会对不上。

用法：python3 tool/make_source.py 安装包.ipa 输出.json 安装包下载地址 图标地址 说明文件
"""

import datetime
import hashlib
import json
import pathlib
import plistlib
import re
import sys
import zipfile

ipa, out, download_url, icon_url, notes_file = sys.argv[1:6]
app_dir = pathlib.Path(__file__).resolve().parent.parent

with zipfile.ZipFile(ipa) as z:
    plists = [
        plistlib.loads(z.read(n))
        for n in z.namelist()
        if re.fullmatch(r"Payload/[^/]+\.app/(PlugIns/[^/]+\.appex/)?Info\.plist", n)
    ]
main = next(p for p in plists if p["CFBundlePackageType"] == "APPL")

# AltStore 安装时会核对：App 里有、来源里没写的权限，会拒绝安装
privacy = {k: v for p in plists for k, v in p.items() if "UsageDescription" in k}
entitlements = sorted(
    {k for f in app_dir.glob("ios/*/*.entitlements") for k in plistlib.loads(f.read_bytes())}
)

notes = [
    line
    for line in pathlib.Path(notes_file).read_text(encoding="utf-8").strip().splitlines()
    if not line.startswith("Co-Authored-By:")
]
data = pathlib.Path(ipa).read_bytes()

source = {
    "name": "Reach",
    "identifier": "io.github.fatassasin.stableconnect.source",
    "subtitle": "在手机上用自己的电脑",
    "iconURL": icon_url,
    "website": "https://github.com/fatassasin/StableConnect",
    "apps": [
        {
            "name": main["CFBundleDisplayName"],
            "bundleIdentifier": main["CFBundleIdentifier"],
            "developerName": "fatassasin",
            "subtitle": "在手机上用自己的电脑",
            "localizedDescription": "通过 Tailscale 连接自己的电脑：实时画面、触控、键盘、声音和文件。",
            "iconURL": icon_url,
            "category": "utilities",
            "versions": [
                {
                    "version": main["CFBundleShortVersionString"],
                    "buildVersion": main["CFBundleVersion"],
                    "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                    "localizedDescription": "\n".join(notes).strip(),
                    "downloadURL": download_url,
                    "size": len(data),
                    "sha256": hashlib.sha256(data).hexdigest(),
                    "minOSVersion": main["MinimumOSVersion"],
                }
            ],
            "appPermissions": {"entitlements": entitlements, "privacy": privacy},
        }
    ],
    "news": [],
}
pathlib.Path(out).write_text(json.dumps(source, ensure_ascii=False, indent=2), encoding="utf-8")
