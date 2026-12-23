#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
SFCookie one-click build:
  bump version (patch +1) -> sync 3 places -> compile dylib -> pack deb -> verify

Usage:
  python build.py             # bump version then build
  python build.py --no-bump   # rebuild without changing version
"""
import io
import os
import re
import struct
import subprocess
import sys
import tarfile
import time

try:
    sys.stdout.reconfigure(encoding='utf-8', errors='replace')
except Exception:
    pass

HERE = os.path.dirname(os.path.abspath(__file__))
LLVM_BIN = os.environ.get('LLVM_BIN', r'D:\WorkBuddy存储\_deps\llvm\clang+llvm-18.1.8-x86_64-pc-windows-msvc\bin')
SDK = os.environ.get('IOS_SDK', r'D:\WorkBuddy存储\_deps\ios-sdk\sdks-master\iPhoneOS16.5.sdk')

SRC = os.path.join(HERE, 'SFCookie.m')
CONTROL = os.path.join(HERE, 'control')
PLIST = os.path.join(HERE, 'SFCookie.plist')
DYLIB = os.path.join(HERE, 'SFCookie.dylib')

PACKAGE = 'com.sfck.sfcookie'


def read_version():
    ctrl = open(CONTROL, encoding='utf-8').read()
    m = re.search(r'^Version:\s*([0-9.]+)', ctrl, re.M)
    if not m:
        raise SystemExit('Version line not found in control')
    return m.group(1)


def bump(v):
    parts = v.split('.')
    parts[-1] = str(int(parts[-1]) + 1)
    return '.'.join(parts)


def sync_version(v):
    """sync 3 places: SFCookie.m version.text / control Version / deb filename"""
    src = open(SRC, encoding='utf-8').read()
    src2 = re.sub(r'version\.text = @"版本号 v[0-9.]+";',
                  'version.text = @"版本号 v%s";' % v, src)
    if src2 == src:
        raise SystemExit('version.text line not found in SFCookie.m')
    open(SRC, 'w', encoding='utf-8', newline='\n').write(src2)

    ctrl = open(CONTROL, encoding='utf-8').read()
    ctrl2 = re.sub(r'^Version:\s*[0-9.]+', 'Version: %s' % v, ctrl, flags=re.M)
    if ctrl2 == ctrl:
        raise SystemExit('Version line not found in control')
    open(CONTROL, 'w', encoding='utf-8', newline='\n').write(ctrl2)


def build_dylib():
    clang = os.path.join(LLVM_BIN, 'clang.exe')
    cmd = [
        clang, '-target', 'arm64-apple-ios15.0.0', '-isysroot', SDK,
        '-fobjc-arc', '-dynamiclib', '-fuse-ld=lld', '-Wall', '-Wno-unused-parameter',
        '-Wl,-undefined,dynamic_lookup', '-Wl,-adhoc_codesign',
        '-Wl,-install_name,@rpath/SFCookie.dylib',
        '-framework', 'Foundation', '-framework', 'UIKit', '-framework', 'WebKit', '-lobjc',
        '-o', DYLIB, SRC,
    ]
    r = subprocess.run(cmd, capture_output=True)
    out = (r.stdout + r.stderr).decode('utf-8', errors='replace')
    if r.returncode != 0:
        print(out)
        raise SystemExit('clang failed: exit %d' % r.returncode)
    if out.strip():
        print(out.strip())


def tar_gz(entries):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode='w:gz', format=tarfile.GNU_FORMAT) as t:
        for name, data, mode in entries:
            ti = tarfile.TarInfo(name)
            ti.size = len(data)
            ti.mode = mode
            ti.mtime = int(time.time())
            ti.uid = 0
            ti.gid = 0
            ti.uname = 'root'
            ti.gname = 'wheel'
            t.addfile(ti, io.BytesIO(data))
    return buf.getvalue()


def ar_member(name, data):
    hdr = f"{name:<16}{int(time.time()):<12}{0:<6}{0:<6}{0o100644:<8o}{len(data):<10}".encode() + b"`\n"
    return hdr + data + (b'\n' if len(data) % 2 else b'')


def make_deb(ver):
    d = open(DYLIB, 'rb').read()
    control = open(CONTROL, 'rb').read()
    plist = open(PLIST, 'rb').read()
    data_tar = tar_gz([
        ('./Library/MobileSubstrate/DynamicLibraries/SFCookie.dylib', d, 0o644),
        ('./Library/MobileSubstrate/DynamicLibraries/SFCookie.plist', plist, 0o644),
    ])
    deb = (b'!<arch>\n'
           + ar_member('debian-binary', b'2.0\n')
           + ar_member('control.tar.gz', tar_gz([('./control', control, 0o644)]))
           + ar_member('data.tar.gz', data_tar))
    deb_path = os.path.join(HERE, '%s_%s_iphoneos-arm.deb' % (PACKAGE, ver))
    open(deb_path, 'wb').write(deb)
    for f in os.listdir(HERE):
        if f.startswith(PACKAGE + '_') and f.endswith('.deb') and f != os.path.basename(deb_path):
            os.remove(os.path.join(HERE, f))
    return deb_path


def main():
    no_bump = '--no-bump' in sys.argv
    ver = read_version()
    if not no_bump:
        new = bump(ver)
        sync_version(new)
        print('version: %s -> %s' % (ver, new))
        ver = new
    else:
        print('version: %s (no bump)' % ver)

    build_dylib()

    d = open(DYLIB, 'rb').read()
    magic, ct, cst, ft = struct.unpack('<IiiI', d[:16])
    needle = ('版本号 v%s' % ver).encode('utf-16-le')
    print('dylib: %d bytes | sizeof=%d mh_dylib=%s | version string in dylib: %s'
          % (len(d), len(d), ft == 6, needle in d))

    deb = make_deb(ver)
    print('deb: %s (%d bytes)' % (os.path.basename(deb), os.path.getsize(deb)))
    print('done.')


if __name__ == '__main__':
    main()
