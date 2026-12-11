#!/usr/bin/env python3
"""Draws the Flickerless icons: a round-lens webcam on a light tile.

    pip3 install cairocffi pillow
    python3 Resources/make_icon.py

Writes Resources/icon1024.png (README header), Resources/AppIcon.icns (app icon)
and Resources/MenuIcon@2x.png (menu-bar template image, 36 px).
"""
import math
import os

import cairocffi as cairo
from PIL import Image, ImageDraw

S = 1024
TILE_BG = ["#f5f5f7", "#d9d9de"]
BODY = ["#3a3a3e", "#1c1c1f"]
GLASS = ["#2c2c30", "#101012", "#000000"]
STAND = ["#2b2b2e", "#131315"]

CX, CY = 512, 430      # lens centre
HOUSING_R = 220        # outer housing radius
FACE_R = 150           # glass face radius inside the bezel


def hexc(h):
    h = h.lstrip("#")
    return tuple(int(h[i:i + 2], 16) / 255 for i in (0, 2, 4))


def rrect(c, x, y, w, h, r):
    c.new_sub_path()
    c.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    c.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    c.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    c.arc(x + r, y + r, r, math.pi, 1.5 * math.pi)
    c.close_path()


def lin(c_from, c_to, stops):
    g = cairo.LinearGradient(*c_from, *c_to)
    for pos, col in stops:
        g.add_color_stop_rgb(pos, *hexc(col))
    return g


def circle(c, x, y, r):
    c.arc(x, y, r, 0, 2 * math.pi)


def draw_tile(c):
    for i in range(20, 0, -1):
        rrect(c, 100 - i * 0.3, 112 - i * 0.2 + i * 0.6, 824 + i * 0.6, 824 + i * 0.6, 186 + i * 0.3)
        c.set_source_rgba(0, 0, 0, 0.006)
        c.fill()
    rrect(c, 100, 100, 824, 824, 186)
    c.set_source(lin((0, 100), (0, 924), [(0, TILE_BG[0]), (1, TILE_BG[1])]))
    c.fill_preserve()
    c.set_line_width(3)
    c.set_source_rgba(1, 1, 1, 0.10)
    c.stroke()


def draw_webcam(c):
    c.set_line_cap(cairo.LINE_CAP_ROUND)

    # Neck and foot, behind the housing.
    rrect(c, 436, 600, 152, 180, 40)
    c.set_source(lin((0, 600), (0, 780), [(0, STAND[0]), (1, STAND[1])]))
    c.fill()
    rrect(c, 352, 752, 320, 56, 28)
    c.set_source(lin((0, 752), (0, 808), [(0, STAND[0]), (1, STAND[1])]))
    c.fill()

    # Round housing.
    circle(c, CX, CY, HOUSING_R)
    c.set_source(lin((0, CY - HOUSING_R), (0, CY + HOUSING_R), [(0, BODY[0]), (1, BODY[1])]))
    c.fill()
    circle(c, CX, CY, HOUSING_R - 1.5)
    c.set_line_width(3)
    c.set_source_rgba(1, 1, 1, 0.08)
    c.stroke()

    # Glass face with concentric lens rings.
    g = cairo.RadialGradient(CX - 50, CY - 60, 10, CX, CY, FACE_R)
    for pos, col in zip((0, 0.6, 1), GLASS):
        g.add_color_stop_rgb(pos, *hexc(col))
    circle(c, CX, CY, FACE_R)
    c.set_source(g)
    c.fill()
    for r, a in ((118, 0.07), (86, 0.07), (56, 0.06)):
        circle(c, CX, CY, r)
        c.set_source_rgba(1, 1, 1, a)
        c.set_line_width(4)
        c.stroke()

    # Centre element of the lens.
    g = cairo.RadialGradient(CX - 8, CY - 10, 4, CX, CY, 38)
    g.add_color_stop_rgb(0, *hexc("#6a625a"))
    g.add_color_stop_rgb(0.5, *hexc("#2a2622"))
    g.add_color_stop_rgb(1, *hexc("#050505"))
    circle(c, CX, CY, 38)
    c.set_source(g)
    c.fill()
    circle(c, CX - 12, CY - 14, 7)
    c.set_source_rgba(1, 1, 1, 0.35)
    c.fill()

    # Glare on the housing, top left.
    g = cairo.LinearGradient(CX - 200, CY - 200, CX, CY)
    g.add_color_stop_rgba(0, 1, 1, 1, 0.20)
    g.add_color_stop_rgba(1, 1, 1, 1, 0)
    c.arc(CX - 30, CY - 30, 185, math.pi * 1.1, math.pi * 1.6)
    c.set_line_width(20)
    c.set_source(g)
    c.stroke()

    # Status LED on the lower bezel.
    circle(c, CX, CY + 170, 14)
    c.set_source_rgba(1, 1, 1, 0.10)
    c.fill()
    circle(c, CX, CY + 170, 7)
    c.set_source_rgba(1, 1, 1, 0.85)
    c.fill()


def draw_app_icon(out):
    surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, S, S)
    c = cairo.Context(surf)
    draw_tile(c)
    draw_webcam(c)
    surf.write_to_png(out)


def draw_menu_icon(out):
    """Monochrome template (black + alpha) at 36 px, drawn at 8x and downsampled."""
    K = 8
    N = 36 * K

    def p(v):
        return v * K

    ink = Image.new("L", (N, N), 0)
    d = ImageDraw.Draw(ink)
    d.ellipse((p(18 - 9), p(14 - 9), p(18 + 9), p(14 + 9)), outline=255, width=int(2.0 * K))
    d.ellipse((p(18 - 2.6), p(14 - 2.6), p(18 + 2.6), p(14 + 2.6)), fill=255)
    d.line([(p(18), p(23)), (p(18), p(28))], fill=255, width=int(2.2 * K))
    d.line([(p(11), p(31)), (p(25), p(31))], fill=255, width=int(2.4 * K))

    img = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    img.putalpha(ink)
    img.resize((36, 36), Image.Resampling.LANCZOS).save(out)


if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    png = os.path.join(here, "icon1024.png")
    draw_app_icon(png)
    Image.open(png).save(os.path.join(here, "AppIcon.icns"),
                         sizes=[(16, 16), (32, 32), (64, 64), (128, 128), (256, 256), (512, 512), (1024, 1024)])
    draw_menu_icon(os.path.join(here, "MenuIcon@2x.png"))
    print("Wrote icon1024.png, AppIcon.icns and MenuIcon@2x.png")
