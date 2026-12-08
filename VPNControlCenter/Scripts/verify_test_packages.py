#!/usr/bin/env python3
"""Static checks on FINAL deb payloads, not only pre-packaging objects. No iOS execution."""
import pathlib,subprocess,tempfile,plistlib,struct,json,hashlib,re,sys,shutil
from macho_signature import verify_embedded_signature
ROOT=pathlib.Path(__file__).resolve().parents[1]
DIST=pathlib.Path(sys.argv[1] if len(sys.argv)>1 else ROOT/'dist').resolve()

def macho(path):
    data=path.read_bytes();assert data[:4]==b'\xca\xfe\xba\xbe','Expected universal Mach-O'
    result=[]
    for i in range(struct.unpack_from('>I',data,4)[0]):
        cpu,sub,off,size,align=struct.unpack_from('>IIIII',data,8+20*i)
        assert cpu==0x100000c and off+size<=len(data)
        b=data[off:off+size];magic,cputype,subtype,ft,ncmds,cmdsize,flags=struct.unpack_from('<7I',b)
        assert magic==0xfeedfacf and ft==6,'Expected MH_DYLIB'
        pos=32;commands=[];install='';minimum=None;classstrings=b'';dependencies=[];signature=[]
        for _ in range(ncmds):
            cmd,cs=struct.unpack_from('<II',b,pos);commands.append(cmd)
            if cmd==0xd:
                no=struct.unpack_from('<I',b,pos+8)[0];install=b[pos+no:pos+cs].split(b'\0')[0].decode()
            if cmd in (0xc,0x80000018,0x8000001f):
                no=struct.unpack_from('<I',b,pos+8)[0];dependencies.append(b[pos+no:pos+cs].split(b'\0')[0].decode())
            if cmd==0x32:
                plat,mi,sdk=struct.unpack_from('<III',b,pos+8);assert plat==2;minimum=mi
            if cmd in (0x21,0x2c):assert struct.unpack_from('<I',b,pos+16)[0]==0,'Encrypted output unexpected'
            if cmd==0x19:
                nsects=struct.unpack_from('<I',b,pos+64)[0]
                for j in range(nsects):
                    q=pos+72+j*80;name=b[q:q+16].split(b'\0')[0]
                    if name==b'__objc_classname':
                        addr,sz,fo=struct.unpack_from('<QQI',b,q+32);classstrings=b[fo:fo+sz]
            if cmd==0x1d:
                co,cn=struct.unpack_from('<II',b,pos+8);assert cn>0 and co+cn<=len(b),'Invalid code signature'
                signature=verify_embedded_signature(b,co,cn)
            pos+=cs
        assert b'_customGlobeMask\0' in b, 'Compiled custom-glyph alpha mask is missing'
        for ivar in (b'_vectorSize\0', b'_vectorOnColor\0', b'_vectorOffColor\0'):
            assert ivar in b, 'Compiled independent vector appearance is missing'
        assert pos==32+cmdsize
        assert 0x1d in commands,'Missing ad-hoc signature'
        if sub&0xffffff==2:assert 0x80000034 in commands,'arm64e requires chained fixups'
        assert minimum is not None and minimum<=0x0f0000,'Unexpected deployment version above iOS 15'
        for name in (b'BCVModule',b'BCVContentViewController',b'BCVTileView',b'BCVCompactButtonController',
                     b'BCVAppearanceSettingsController',b'BCVAppearanceCell',b'BCVAppearanceSectionView',
                     b'BCVAppearanceSliderCell',b'BCVAppearanceColorCell',b'BCVAppearanceTableAdapter'):
            assert name in classstrings,'Missing class '+name.decode()
        assert '/System/Library/PrivateFrameworks/Preferences.framework/Preferences' in dependencies, 'Missing explicit Preferences linkage'
        assert all(d.startswith(('/System/Library/', '/usr/lib/')) for d in dependencies), dependencies
        result.append({'arch':'arm64e' if sub&0xffffff==2 else 'arm64','install_name':install,'minimum_encoded':minimum,'code_signature':signature,'dependencies':dependencies,'chained_fixups':0x80000034 in commands})
    assert {x['arch'] for x in result}=={'arm64','arm64e'}
    return result

def png(path):
    b=path.read_bytes();assert b[:8]==b'\x89PNG\r\n\x1a\n';w,h=struct.unpack_from('>II',b,16)
    assert w>0 and h>0;return {'width':w,'height':h,'color_type':b[25]}

notes=[]
for scheme,prefix,arch in [('Rootless','var/jb','iphoneos-arm64'),('RootHide','','iphoneos-arm64e')]:
    path=DIST/f'VPN切换_3.4_{scheme}.deb';assert path.is_file(),path
    fields=subprocess.check_output(['dpkg-deb','-f',str(path),'Package','Version','Architecture','Icon','Description'],text=True)
    metadata=dict(line.split(': ',1) for line in fields.splitlines() if ': ' in line)
    icon_url='https://raw.githubusercontent.com/ytj291148207-design/VPNControlCenter/vpn-3.0-sileo-icon/VPNControlCenter/Resources/IconSquare.png'
    description=next(line.removeprefix('Description: ') for line in (ROOT/'control').read_text().splitlines() if line.startswith('Description: '))
    assert metadata=={'Package':'com.brkr1.tweaks.betterccvpn','Version':'3.4',
                      'Architecture':arch,'Icon':icon_url,'Description':description},metadata
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(['dpkg-deb','-x',str(path),tmp],check=True)
        bundle=pathlib.Path(tmp)/prefix/'Library/ControlCenter/Bundles/BetterCCVPN.bundle'
        assert bundle.is_dir(),bundle
        info=plistlib.loads((bundle/'Info.plist').read_bytes())
        for key,value in {'CFBundleName':'VPN切换','CFBundleExecutable':'BetterCCVPN','NSPrincipalClass':'BCVModule','CFBundleShortVersionString':'3.4','CFBundleVersion':'35','MinimumOSVersion':'15.0','CCSPreferencesRootListController':'BCVAppearanceSettingsController'}.items():assert info.get(key)==value,(key,info.get(key))
        assert info['CCSModuleSize']['Portrait']=={'Width':1,'Height':1}
        icons=['Icon.png','Icon@2x.png','Icon@3x.png','IconSquare.png','SettingsIcon.png','SettingsIcon@2x.png','SettingsIcon@3x.png']
        imageinfo={name:png(bundle/name) for name in icons}
        for name in icons:
            assert (bundle/name).read_bytes()==(ROOT/'Resources'/name).read_bytes(), 'Packaged icon mismatch: '+name
        square=(bundle/'IconSquare.png').read_bytes()
        assert square==(ROOT/'Artwork/SileoIcon-1024.png').read_bytes(), 'Sileo icon differs from same-design square asset'
        assert imageinfo['IconSquare.png']['width']==imageinfo['IconSquare.png']['height']==1024
        sileo_icon={'control_url':metadata['Icon'],'asset':'IconSquare.png',
                    'sha256':hashlib.sha256(square).hexdigest(),'width':1024,'height':1024,
                    'all_control_center_icons_unchanged':True,'remote_download_checked':False}
        assert (bundle/'CustomGlyph-README.md').read_bytes()==(ROOT/'Resources/CustomGlyph-README.md').read_bytes(), 'Stale custom glyph instructions'
        custom=ROOT/'Resources/CustomGlyph.png'
        if custom.is_file():assert (bundle/'CustomGlyph.png').read_bytes()==custom.read_bytes()
        else:assert not (bundle/'CustomGlyph.png').exists(),'Default must retain animated vector globe'
        slices=macho(bundle/'BetterCCVPN')
        for x in slices:
            if scheme=='RootHide':assert x['install_name'].startswith('@loader_path/.jbroot/'),x
            else:assert '/var/jb/' in x['install_name'],x
        notes.append({'scheme':scheme,'filename':path.name,'sha256':hashlib.sha256(path.read_bytes()).hexdigest(),'fields':fields,'slices':slices,'icons':imageinfo,'sileo_icon':sileo_icon,'custom_png_default':False})

rows=(ROOT/'Sources/BCVRowView.m').read_text();tile=(ROOT/'Sources/BCVTileView.m').read_text()
content=(ROOT/'Sources/BCVContentViewController.m').read_text()+(ROOT/'Sources/BCVContentViewController.h').read_text()
assert 'colorWithAlphaComponent:0.28' in rows and 'colorWithAlphaComponent:0.26' in rows
assert 'CCUIButtonModuleViewController' in content,'Native button controller required'
assert 'MTMaterialView' not in tile and '_highlightGlass' not in tile,'No hand-built selected material'
assert 'reloadCustomGlyphIfNeeded' in tile and 'CustomGlyph' in tile
for name in ('_orbitTrack','_cometLayer','_pulseRing','_globeFill','_globe'):assert name in tile
(DIST/'package-validation.json').write_text(json.dumps({'static_only':True,'device_tested':False,'packages':notes},ensure_ascii=False,indent=2)+'\n')
print('PASS: final Rootless/RootHide payloads, arm64+arm64e, signatures, chained fixups, iOS 15 deployment, plist, icons, vector default and source invariants.')
