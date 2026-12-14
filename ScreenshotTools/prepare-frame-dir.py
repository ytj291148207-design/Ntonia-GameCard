"""Give mobile a private data directory; never chown an executable or parent.
Run after the root-owner-group repack, for both final install prefixes.
"""
import io
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile


def prepare(name):
    deb = Path(name).resolve()
    arch = subprocess.check_output(['dpkg-deb', '-f', str(deb), 'Architecture'], text=True).strip()
    prefix = {'iphoneos-arm64': './var/jb/', 'iphoneos-arm64e': './'}[arch]
    folder = prefix + 'Library/Application Support/ScreenshotTools'
    with tempfile.TemporaryDirectory(dir=deb.parent) as tmp:
        tmp = Path(tmp)
        data = subprocess.check_output(['dpkg-deb', '--fsys-tarfile', str(deb)])
        with tarfile.open(fileobj=io.BytesIO(data), mode='r:') as src, tarfile.open(tmp/'data.tar.gz', 'w:gz', format=tarfile.GNU_FORMAT) as dest:
            assert any(m.name.removeprefix('./') == prefix[2:]+'Library/MobileSubstrate/DynamicLibraries/ScreenshotTools.dylib' for m in src)
            for m in src.getmembers():
                assert not m.name.removeprefix('./').startswith(folder[2:])
                # Do not carry macOS runner uid/gid into the mobile installation.
                m.uid = m.gid = 0
                m.uname, m.gname = 'root', 'wheel'
                dest.addfile(m, src.extractfile(m) if m.isfile() else None)
            if not any(m.name.removeprefix('./')==prefix[2:]+'Library/Application Support' for m in src):
                parent=tarfile.TarInfo(prefix+'Library/Application Support')
                parent.type=tarfile.DIRTYPE
                parent.mode=0o755
                dest.addfile(parent)
            d = tarfile.TarInfo(folder)
            d.uid = d.gid = 501
            d.uname = d.gname = 'mobile'
            d.type = tarfile.DIRTYPE
            d.mode = 0o700
            dest.addfile(d)
        # Assemble a standard ar without BSD extended member names.
        raw = subprocess.check_output(['dpkg-deb', '--ctrl-tarfile', str(deb)])
        import gzip
        with (tmp/'final.deb').open('wb') as out:
            out.write(b'!<arch>\n')
            for key, blob in [('debian-binary', b'2.0\n'), ('control.tar.gz',gzip.compress(raw)),
                              ('data.tar.gz',(tmp/'data.tar.gz').read_bytes())]:
                header=f'{key:<16}{0:<12}{0:<6}{0:<6}{"100644":<8}{len(blob):<10}`\n'.encode('ascii')
                assert len(header)==60
                out.write(header+blob+(b'\n' if len(blob)%2 else b''))
        data = subprocess.check_output(['dpkg-deb', '--fsys-tarfile', str(tmp/'final.deb')])
        with tarfile.open(fileobj=io.BytesIO(data)) as src:
            d = src.getmember(folder)
            assert d.isdir() and (d.uid, d.gid, d.mode)==(501,501,0o700)
            assert all(not m.uid and not m.gid for m in src if m.name!=folder)
        os.replace(tmp/'final.deb', deb)
        print(arch, folder, 'mobile:mobile 0700')


if __name__=='__main__':
    for file in sys.argv[1:]:
        prepare(file)
