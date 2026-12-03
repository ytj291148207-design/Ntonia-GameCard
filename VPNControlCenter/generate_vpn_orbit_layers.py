from PIL import Image,ImageDraw
import os,math
R='/var/minis/workspace/VPNControlCenter/Resources'
WHITE=(255,255,255,255); S=126

def save_set(name,drawfn):
 im=Image.new('RGBA',(S,S),(0,0,0,0)); drawfn(ImageDraw.Draw(im),S)
 for px,suffix in [(42,''),(84,'@2x'),(126,'@3x')]:
  im.resize((px,px),Image.Resampling.LANCZOS).save(os.path.join(R,name+suffix+'.png'))

def globe(d,n):
 c=n/2; rx=n*.245; ry=n*.31
 d.ellipse((c-rx,c-ry,c+rx,c+ry),outline=WHITE,width=5)
 d.arc((c-rx*.5,c-ry,c+rx*.5,c+ry),90,270,fill=WHITE,width=3)
 d.arc((c-rx*.5,c-ry,c+rx*.5,c+ry),270,90,fill=WHITE,width=3)
 d.arc((c-rx,c-ry*.4,c+rx,c+ry*.4),0,180,fill=WHITE,width=3)
 d.arc((c-rx,c-ry*.4,c+rx,c+ry*.4),180,360,fill=WHITE,width=3)

def track(d,n):
 c=n/2;rx=n*.46;ry=n*.25
 d.ellipse((c-rx,c-ry,c+rx,c+ry),outline=WHITE,width=5)

def arrow(d,n):
 c=n/2;rx=n*.46;ry=n*.25
 # Almost the complete orbit remains visible; a short gap gives the tangent
 # arrowhead a clean tip. Rotating this layer makes a visible 360-degree lap.
 ang=[math.radians(a) for a in range(36,324,2)]
 pts=[(c+rx*math.cos(a),c+ry*math.sin(a)) for a in ang]
 d.line(pts,fill=WHITE,width=7,joint='curve')
 a=ang[-1];tip=(c+rx*math.cos(a),c+ry*math.sin(a));tx=-rx*math.sin(a);ty=ry*math.cos(a);ln=math.hypot(tx,ty);tx/=ln;ty/=ln
 base=(tip[0]-tx*15,tip[1]-ty*15);nx=-ty;ny=tx
 d.polygon([tip,(base[0]+nx*8,base[1]+ny*8),(base[0]-nx*8,base[1]-ny*8)],fill=WHITE)
for n,f in [('GlobeGlyph',globe),('OrbitTrack',track),('OrbitArrow',arrow)]:save_set(n,f)
print('Generated GlobeGlyph/OrbitTrack/OrbitArrow at 42/84/126px')