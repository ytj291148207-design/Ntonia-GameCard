import ctypes as c, pathlib, sys, tempfile, zipfile
class Pair(c.Structure):
    _fields_=[('png',c.c_uint32),('cfg',c.c_uint32),('title',c.c_char*1025)]
class Catalog(c.Structure):
    _fields_=[('count',c.c_size_t),('pairs',Pair*4096)]
class Content(c.Structure):
    _fields_=[('png',c.c_void_p),('cfg',c.c_void_p),('pngLength',c.c_size_t),('cfgLength',c.c_size_t)]
lib=c.CDLL(sys.argv[1]); lib.STZipListFile.argtypes=[c.c_char_p,c.POINTER(Catalog)]; lib.STZipListFile.restype=c.c_int
lib.STZipExtractFile.argtypes=[c.c_char_p,Pair,c.POINTER(Content)];lib.STZipExtractFile.restype=c.c_int
free=c.CDLL(None).free;free.argtypes=[c.c_void_p]
def verify(z):
    cat=Catalog(); result=lib.STZipListFile(str(z).encode(),c.byref(cat)); assert result==0,(result,z)
    assert cat.count==1,cat.count
    out=Content(); assert lib.STZipExtractFile(str(z).encode(),cat.pairs[0],c.byref(out))==0
    png=c.string_at(out.png,out.pngLength);cfg=c.string_at(out.cfg,out.cfgLength)
    free(out.png);free(out.cfg)
    return png,cfg
large='--large' in sys.argv
if len(sys.argv)>2 and sys.argv[2]!='--large':
    path=pathlib.Path(sys.argv[2]).resolve(); root=pathlib.Path(sys.argv[3]);
    assert verify(path)==((root/'8.png').read_bytes(),(root/'8.cfg').read_bytes())
    print('Streaming file API extracts the user-provided ZIP byte-exactly')
else:
    with tempfile.TemporaryDirectory() as tmp:
        root=pathlib.Path(tmp);path=root/'fixture.zip'
        (root/'8.png').write_bytes(b'PNG payload')
        (root/'8.cfg').write_bytes(b'CFG payload')
        with zipfile.ZipFile(path,'w',compression=zipfile.ZIP_DEFLATED) as z:
            z.write(root/'8.png','nested/8.png');z.write(root/'8.cfg','nested/8.cfg')
        assert verify(path)==(b'PNG payload',b'CFG payload')
        print('Streaming file API imports nested same-name PNG+CFG')
        if large:
            huge=root/'105MiB.zip'
            with zipfile.ZipFile(huge,'w',compression=zipfile.ZIP_STORED) as z:
                z.writestr('100.png',b'PNG payload');z.writestr('100.cfg',b'CFG payload')
                with z.open('unrelated-large.dat','w',force_zip64=True) as f:
                    block=(b'large-unrelated-payload'*43690)[:1048576]
                    for _ in range(110):f.write(block)
            assert huge.stat().st_size>96*1024*1024,huge.stat().st_size
            assert verify(huge)==(b'PNG payload',b'CFG payload')
            print('Streaming ZIP over old 96 MiB ceiling passes (%.1f MiB)'%(huge.stat().st_size/1048576))
