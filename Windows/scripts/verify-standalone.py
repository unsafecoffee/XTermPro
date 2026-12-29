"""Verify the offline x64 distribution, optionally against an extracted Microsoft cabinet."""
import argparse
import hashlib
import json
import re
import struct
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument('out', nargs='?', type=Path, default=root/'out')
parser.add_argument('--runtime', type=Path, help='Original directory containing msedgewebview2.exe')
args = parser.parse_args()
if not __debug__:
    raise SystemExit('Run without -O to keep verification enabled')
version = json.loads((root/'package.json').read_text(encoding='utf-8'))['version']
pins = (root/'internal/fixed/runtime.go').read_text(encoding='utf-8')
fixed, cabinet, full = [re.search(r'\b'+k+r'\s*=\s*"([0-9a-f.]+)"', pins)[1]
                         for k in ('Version', 'CabinetSHA256', 'fullSHA256')]
name = f'XTerm-Pro-{version}-windows-x64-standalone.zip'
archive = args.out/name
prefix = 'XTerm Pro Portable/'
runtime = prefix+'Runtime/'
base = {prefix+s for s in ('XTerm Pro.exe','LICENSE.txt','README.txt','THIRD-PARTY.txt')}

def digest(stream):
    h = hashlib.sha256()
    while block := stream.read(256*1024):
        h.update(block)
    return h.digest()

def pe(b, gui=False):
    off, = struct.unpack_from('<I', b, 60)
    assert b[:2] == b'MZ' and b[off:off+4] == b'PE\x00\x00'
    assert struct.unpack_from('<H', b, off+4)[0] == 0x8664
    if gui:
        assert struct.unpack_from('<H', b, off+24+68)[0] == 2

with archive.open('rb') as f:
    assert (args.out/'STANDALONE-SHA256.txt').read_text().strip() == digest(f).hex()+'  '+name
with ZipFile(archive) as z:
    assert len(z.namelist()) == len({s.casefold() for s in z.namelist()})
    assert {s for s in z.namelist() if not s.startswith(runtime)} == base
    assert all(i.compress_type==ZIP_DEFLATED and not (i.flag_bits & 1) for i in z.infolist())
    assert z.read(prefix+'LICENSE.txt') == (root.parent/'LICENSE').read_bytes()
    guide = z.read(prefix+'README.txt').decode('utf-8-sig')
    third = z.read(prefix+'THIRD-PARTY.txt').decode()
    assert version in guide and fixed in guide and fixed in third and cabinet in third
    assert 'Data' in guide and '--self-test' in guide and 'LOCALAPPDATA' not in guide
    assert 'setup.exe' not in guide and 'Evergreen' not in guide
    app = z.read(prefix+'XTerm Pro.exe')
    pe(app, gui=True)
    assert version.encode('utf-16le') in app
    # Go can lower short string comparisons to immediate word-sized loads.
    for sig in (b'asInvoker', b'permonitorv2', b'XTermProStandalone', b'--self-t', b'--terminal-window',
                b'frontend/dist/main.js', b'frontend/dist/walls/train.jpg', b'filterFiles', b'transferFiltered',
                b'FileGroupDescriptorW', b'XTermProTerminalView', b'wv2runtime.error', fixed.encode(), full.encode()):
        assert sig in app, sig
    for sig in (str(root).encode(), b'XTP_UI_TOKEN', b'XTP_STANDALONE_LAB', b'XTP_LAB_PY', b'wv2runtime.browser'):
        assert sig not in app, sig

    items = {m[len(runtime):] for m in z.namelist() if m.startswith(runtime)}
    assert len(items) == 258
    if args.runtime:
        assert items == {p.relative_to(args.runtime).as_posix() for p in args.runtime.rglob('*') if p.is_file()}
    dirs = set()
    for item in items:
        assert '\\' not in item and not any(s in ('', '.', '..') or ':' in s for s in item.split('/'))
        dirs.update('/'.join(item.split('/')[:i]) for i in range(1,len(item.split('/'))))
    h = hashlib.sha256()
    for item in sorted(items|dirs, key=lambda p: p.split('/')):
        if item in dirs:
            h.update(f'D {item}\n'.encode())
        else:
            info = z.getinfo(runtime+item)
            h.update(f'F {item} {info.file_size}\n'.encode())
            with z.open(info) as f:
                value = digest(f)
            h.update(value)
            if args.runtime:
                with (args.runtime/item).open('rb') as f:
                    assert digest(f) == value, item
    assert h.hexdigest() == full, 'Full runtime does not match the pinned Microsoft payload'
    for file in ('msedgewebview2.exe', 'EBWebView/x64/EmbeddedBrowserWebView.dll'):
        b = z.read(runtime+file)
        pe(b)
        assert fixed.encode('utf-16le') in b
    print('Windows x64 standalone verified', version, 'WebView2', fixed)
    print(len(items), 'runtime files,', len(base), 'app files, no Data or external installer')
    print('ZIP', archive.stat().st_size, 'extracted', sum(i.file_size for i in z.infolist()))
    print('Application SHA-256', hashlib.sha256(app).hexdigest())
