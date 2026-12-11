#!/usr/bin/env python3
"""Draws the Flickerless app icon (a camera lens with a flicker wave settling into a flat line).

    pip3 install cairocffi pillow
    python3 Resources/make_icon.py       # writes Resources/icon1024.png and Resources/AppIcon.icns
"""
import os
import cairocffi as cairo, math
from PIL import Image

S = 1024
LENS_SCALE = 346 / 300
MONO = dict(bg=["#f5f5f7", "#d9d9de"], bezel=["#2b2b2e", "#0f0f10"], rim="#000000",
            glass=["#2c2c30", "#101012", "#000000"], wave=["#ffffff", "#ffffff"], glow=0.8)

def hexc(h): h=h.lstrip('#'); return tuple(int(h[i:i+2],16)/255 for i in (0,2,4))
def rrect(c,x,y,w,h,r):
    c.new_sub_path(); c.arc(x+w-r,y+r,r,-math.pi/2,0); c.arc(x+w-r,y+h-r,r,0,math.pi/2)
    c.arc(x+r,y+h-r,r,math.pi/2,math.pi); c.arc(x+r,y+r,r,math.pi,1.5*math.pi); c.close_path()
def draw(p, out):
    surf=cairo.ImageSurface(cairo.FORMAT_ARGB32,S,S); c=cairo.Context(surf)
    for i in range(20,0,-1):
        rrect(c,100-i*0.3,112-i*0.2+i*0.6,824+i*0.6,824+i*0.6,186+i*0.3); c.set_source_rgba(0,0,0,0.006); c.fill()
    rrect(c,100,100,824,824,186)
    g=cairo.LinearGradient(0,100,0,924); g.add_color_stop_rgb(0,*hexc(p['bg'][0])); g.add_color_stop_rgb(1,*hexc(p['bg'][1]))
    c.set_source(g); c.fill_preserve(); c.set_line_width(3); c.set_source_rgba(1,1,1,0.10); c.stroke()
    cx,cy=512,512
    # Lens at Safari's proportion (about 84% of the tile).
    k=LENS_SCALE; c.translate(cx,cy); c.scale(k,k); c.translate(-cx,-cy)
    g=cairo.LinearGradient(0,cy-300,0,cy+300); g.add_color_stop_rgb(0,*hexc(p['bezel'][0])); g.add_color_stop_rgb(1,*hexc(p['bezel'][1]))
    c.arc(cx,cy,300,0,2*math.pi); c.set_source(g); c.fill()
    c.arc(cx,cy,262,0,2*math.pi); c.set_source_rgb(*hexc(p['rim'])); c.fill()
    g=cairo.RadialGradient(cx-60,cy-80,20,cx,cy,250)
    g.add_color_stop_rgb(0,*hexc(p['glass'][0])); g.add_color_stop_rgb(0.6,*hexc(p['glass'][1])); g.add_color_stop_rgb(1,*hexc(p['glass'][2]))
    c.arc(cx,cy,246,0,2*math.pi); c.set_source(g); c.fill()
    c.arc(cx,cy,170,0,2*math.pi); c.set_source_rgba(1,1,1,0.07); c.set_line_width(6); c.stroke()
    c.save(); c.arc(cx,cy,246,0,2*math.pi); c.clip()
    x0,x1=cx-200,cx+190; pts=[]
    for i in range(400):
        t=i/399; amp=120*max(0.0,1-t/0.62)**1.6; pts.append((x0+(x1-x0)*t, cy+amp*math.sin(t*2*math.pi*5.2)))
    def path():
        c.move_to(*pts[0]); [c.line_to(*q) for q in pts[1:]]
    stops=p['wave']; g=cairo.LinearGradient(x0,0,x1,0)
    for i,col in enumerate(stops): g.add_color_stop_rgb(i/(len(stops)-1),*hexc(col))
    c.set_line_cap(cairo.LINE_CAP_ROUND); c.set_line_join(cairo.LINE_JOIN_ROUND)
    for w,a in [(90,0.06*p.get('glow',1)),(60,0.12*p.get('glow',1))]:
        c.push_group(); path(); c.set_source(g); c.set_line_width(w); c.stroke(); c.pop_group_to_source(); c.paint_with_alpha(a)
    path(); c.set_source(g); c.set_line_width(30); c.stroke(); c.restore()
    c.save(); c.arc(cx,cy,246,0,2*math.pi); c.clip()
    g=cairo.LinearGradient(cx-200,cy-220,cx,cy); g.add_color_stop_rgba(0,1,1,1,0.22); g.add_color_stop_rgba(1,1,1,1,0)
    c.arc(cx-40,cy-60,190,math.pi*1.05,math.pi*1.75); c.set_line_width(26); c.set_source(g); c.stroke(); c.restore()
    surf.write_to_png(out)


if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    png = os.path.join(here, "icon1024.png")
    draw(MONO, png)
    Image.open(png).save(os.path.join(here, "AppIcon.icns"),
                         sizes=[(16, 16), (32, 32), (64, 64), (128, 128), (256, 256), (512, 512), (1024, 1024)])
    print("Wrote", png, "and AppIcon.icns")
