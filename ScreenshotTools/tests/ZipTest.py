import ctypes as c
import io, zipfile, sys, pathlib, json

class Pair(c.Structure):
    _fields_=[('png',c.c_uint32),('cfg',c.c_uint32),('title',c.c_char*1025)]
class Catalog(c.Structure):
    _fields_=[('count',c.c_size_t),('pairs',Pair*4096)]
class Content(c.Structure):
    _fields_=[('png',c.c_void_p),('cfg',c.c_void_p),('pngLength',c.c_size_t),('cfgLength',c.c_size_t)]
lib=c.CDLL(sys.argv[1])
lib.STZipList.argtypes=[c.c_char_p,c.c_size_t,c.POINTER(Catalog)]
lib.STZipExtract.argtypes=[c.c_char_p,c.c_size_t,Pair,c.POINTER(Content)]
free=c.CDLL(None).free
free.argtypes=[c.c_void_p]
free.restype=None

def check(z,expected=1,status=0,read_status=0):
    cat=Catalog()
    code=lib.STZipList(z,len(z),c.byref(cat))
    assert code==status, (code,status)
    if code: return
    assert cat.count==expected,cat.count
    values={}
    for pair in cat.pairs[:cat.count]:
        o=Content()
        result=lib.STZipExtract(z,len(z),pair,c.byref(o))
        assert result==read_status, (result,read_status)
        if result:
            assert not o.png and not o.cfg
            continue
        values[pair.title]=(c.string_at(o.png,o.pngLength),c.string_at(o.cfg,o.cfgLength))
        free(o.png);free(o.cfg)
    return values

def make(entries,method=zipfile.ZIP_DEFLATED):
    buf=io.BytesIO()
    with zipfile.ZipFile(buf,'w',compression=method) as archive:
        for name,value in entries.items(): archive.writestr(name,value)
    return buf.getvalue()

one={'8.png':b'image','8.cfg':b'config'}
for compression in [zipfile.ZIP_STORED,zipfile.ZIP_DEFLATED]:
    assert check(make(one,compression))=={b'8':(b'image',b'config')}
extras={'__MACOSX/._8.cfg':b'ignore','nested/.DS_Store':b'meta','nested/._a.png':b'ignore','readme.txt':b'notes'}
assert check(make({**extras,'nested/A.PNG':b'photo','nested/b.CFG':b'coords'}))=={b'nested/A':(b'photo',b'coords')}
sets={'foo/1.png':b'a','foo/1.cfg':b'b','bar/1.CFG':b'c','bar/1.PNG':b'd','index.png':b'preview'}
assert check(make(sets),2)=={b'foo/1':(b'a',b'b'),b'bar/1':(b'd',b'c')}
assert check(make({'套壳/8.png':b'p','套壳/8.cfg':b'c'}))=={'套壳/8'.encode():(b'p',b'c')}
assert check(make({'a/1.png':b'p','b/1.cfg':b'c',**one}),1)=={b'8':(b'image',b'config')}
check(b'not a zip',status=1)
check(make({'only.png':b'a'}),status=3)
check(make({'p.png':b'a','b.png':b'b','c.cfg':b'c'}),status=5)
check(make({'../junk.png':b'a','../junk.cfg':b'b'}),status=3)
check(make({'A.png':b'1','A.cfg':b'X'*16385}),read_status=2)
check(make(one,zipfile.ZIP_STORED).replace(b'image',b'dummy'),read_status=1)
print('ZIP: stored + deflate, UTF-8, nested, multiple sets, metadata, incomplete, invalid and size limits OK')
if len(sys.argv)>2:
    z=pathlib.Path(sys.argv[2]).read_bytes()
    root=pathlib.Path(sys.argv[3]); img,cfg=check(z)[b'8']
    assert img==(root/'8.png').read_bytes() and cfg==(root/'8.cfg').read_bytes()
    from PIL import Image
    png=Image.open(io.BytesIO(img)); d=json.loads(cfg)
    assert png.size==(d['template_width'],d['template_height'])
    assert png.getpixel((png.width//2,png.height//2))[-1]==0
    corners=[(d[k+'_x'],d[k+'_y']) for k in ('left_top','right_top','right_bottom','left_bottom')]
    class Quad(c.Structure):
        _fields_=[('coords',c.c_double*8)]
    lib.STValidQuad.argtypes=[Quad,c.c_double,c.c_double]
    lib.STValidQuad.restype=c.c_bool
    quad=Quad((c.c_double*8)(*(v for point in corners for v in point)))
    assert lib.STValidQuad(quad,png.width,png.height)
    print('Original pair byte-identical:',len(img),len(cfg),png.size,corners)

# Many template sets must pair in O(n log n), not quadratic time.
many={}
for i in range(520):
    many[f"sets/{i:04d}.png"]=f"image-{i}".encode()
    many[f"sets/{i:04d}.cfg"]=f"cfg-{i}".encode()
result=check(make(many),expected=520)
assert result[b"sets/0519"]==(b"image-519",b"cfg-519")
assert check(make({'a/8.png':b'a','a/8.cfg':b'ac','b/8.png':b'b','b/8.cfg':b'bc'}),2)=={
    b'a/8':(b'a',b'ac'),b'b/8':(b'b',b'bc')}
print('ZIP multi-set matching: 520 pairs and repeated basenames in separate directories OK')
