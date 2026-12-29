"""Check published payloads, including the embedded NSIS files. No Windows VM required."""
import argparse
import hashlib
import json
import shutil
import struct
import subprocess
from pathlib import Path
from zipfile import ZipFile

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument('out', nargs='?', type=Path, default=root/'out')
args = parser.parse_args()
extractor = shutil.which('7zz') or shutil.which('7z')
if not extractor:
    raise SystemExit('7-Zip (7zz or 7z) is required')
package = json.loads((root/'package.json').read_text(encoding='utf-8'))
version = package['version']
manifest = {line[66:]:line[:64] for line in (args.out/'SHA256SUMS.txt').read_text().splitlines()}
assert len(manifest)==4
for arch, code in (('x64',0x8664),('arm64',0xaa64)):
    prefix = f'XTerm-Pro-{version}-windows-{arch}'
    installer = args.out/(prefix+'-setup.exe')
    portable = args.out/(prefix+'-portable.zip')
    for p in (installer,portable):
        assert hashlib.sha256(p.read_bytes()).hexdigest()==manifest[p.name],p
        subprocess.run([extractor,'t',p],stdout=subprocess.DEVNULL,check=True)
    with ZipFile(portable) as z:
        assert z.testzip() is None
        entries=['XTerm Pro.exe','README.txt','LICENSE.txt','THIRD-PARTY.txt']
        assert sorted(z.namelist())==sorted('XTerm Pro/'+name for name in entries)
        for name in entries:
            embedded='XTerm Pro.new' if name=='XTerm Pro.exe' else name
            b=subprocess.check_output([extractor,'x','-so',installer,embedded])
            assert z.read('XTerm Pro/'+name)==b,(arch,name)
        assert z.read('XTerm Pro/LICENSE.txt')==(root.parent/'LICENSE').read_bytes()
        notices=z.read('XTerm Pro/THIRD-PARTY.txt')
        for name, release in package['dependencies'].items():
            assert f'{name} {release}'.encode() in notices,name
        for dep in (b'@xterm/xterm',b'golang.org/x/crypto',b'github.com/wailsapp/wails',b'lucide',
                    b'pinyin-pro ',b'diff ',b'golang.org/x/text '):
            assert dep in notices,dep
        assert version in z.read('XTerm Pro/README.txt').decode('utf-8-sig')
        app=z.read('XTerm Pro/XTerm Pro.exe')
        for signal in (b'XTermProTerminalView', b'--terminal-window', b'runSelected', b'windowOpen',
                       b'pickX', b'windowInit', b'editOutside', b'saveRun',
                       b'filterFiles', b'transferFiltered', b'FileGroupDescriptorW'):
            assert signal in app,signal
        assert version.encode('utf-16le') in app
        assert version.encode('utf-16le') in installer.read_bytes()
        offset,=struct.unpack_from('<I',app,0x3c)
        assert app[:2]==b'MZ' and app[offset:offset+4]==b'PE\x00\x00'
        assert struct.unpack_from('<H',app,offset+4)[0]==code
        assert struct.unpack_from('<H',app,offset+24+68)[0]==2
        for marker in (b'asInvoker',b'permonitorv2',b'XTermProDesktop',b'frontend/dist/main.js',b'frontend/dist/main.css',b'frontend/dist/walls/train.jpg'):
            assert marker in app,marker
        for forbidden in (b'XTP_UI_LAB',b'XTP_UI_TOKEN',b'XTP_LAB_PY',b'localhost:34115',str(root).encode()):
            assert forbidden not in app,forbidden
        print(arch, 'verified identical desktop payload in EXE and ZIP,',len(app),'bytes')
