#!/usr/bin/env python3
"""修复 theos/sdks 的 zip/git 在非 macOS 环境下的 symlink 占位问题。

theos/sdks 里不少 .tbd 是 symlink（例如 libobjc.tbd -> libobjc.A.tbd），
WebKit.framework 也是指向 System/Cryptexes/OS/... 的 symlink。
在 CI 上 checkout 后这些 symlink 可能变成"内容为目标路径的文本文件"，
链接器（ld64.lld）会报 unhandled file type。本脚本把它们还原为真身内容。

用法: python3 fix-sdk-symlinks.py <path-to-iPhoneOSxx.sdk>
"""
import os
import shutil
import sys


def fix_tbd(sdk: str) -> int:
    fixed = 0
    for _ in range(4):
        changed = 0
        for root, _, files in os.walk(sdk):
            for f in files:
                if not (f.endswith('.tbd') or '.tbd.' in f):
                    continue
                p = os.path.join(root, f)
                try:
                    if os.path.getsize(p) >= 400:
                        continue
                    txt = open(p, 'r', errors='ignore').read().strip()
                except OSError:
                    continue
                if not txt or '\n' in txt or '---' in txt:
                    continue
                if not txt.endswith(('.tbd', '.dylib')):
                    continue
                target = os.path.normpath(os.path.join(root, txt))
                if not os.path.exists(target) and 'Versions/Current/' in txt:
                    target = os.path.normpath(
                        os.path.join(root, txt.replace('Versions/Current/', 'Versions/A/'))
                    )
                if os.path.exists(target) and os.path.getsize(target) > 400:
                    shutil.copyfile(target, p)
                    changed += 1
        fixed += changed
        if not changed:
            break
    return fixed


def fix_webkit(sdk: str) -> bool:
    fw = os.path.join(sdk, 'System/Library/Frameworks/WebKit.framework')
    src = os.path.join(sdk, 'System/Cryptexes/OS/System/Library/Frameworks/WebKit.framework')
    if os.path.isfile(fw) and os.path.isdir(src):
        os.remove(fw)
        shutil.copytree(src, fw)
        return True
    return False


if __name__ == '__main__':
    if len(sys.argv) < 2:
        print('usage: fix-sdk-symlinks.py <sdk-dir>')
        sys.exit(2)
    sdk_dir = sys.argv[1]
    print('tbd placeholders fixed:', fix_tbd(sdk_dir))
    print('webkit framework fixed:', fix_webkit(sdk_dir))
