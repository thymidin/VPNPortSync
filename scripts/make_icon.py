#!/usr/bin/env python3
"""Draws Resources/AppIcon.png (1024 px): a shield with two sync arrows."""
import math
import cairocffi as cairo

S = 1024
surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, S, S)
c = cairo.Context(surface)


def rounded_rect(x, y, w, h, r):
    c.new_sub_path()
    c.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    c.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    c.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    c.arc(x + r, y + r, r, math.pi, 3 * math.pi / 2)
    c.close_path()


# Background: macOS icon grid (824 px body, 100 px margin)
x0, size, radius = 100, 824, 185
for i in range(24):  # soft drop shadow
    c.set_source_rgba(0, 0, 0, 0.012)
    rounded_rect(x0 - i / 2, x0 + 10 + i / 2, size + i, size + i, radius + i / 2)
    c.fill()
rounded_rect(x0, x0, size, size, radius)
g = cairo.LinearGradient(0, x0, 0, x0 + size)
g.add_color_stop_rgb(0, 0.24, 0.66, 1.00)
g.add_color_stop_rgb(1, 0.20, 0.27, 0.86)
c.set_source(g)
c.fill_preserve()
c.save()
c.clip()
h = cairo.LinearGradient(0, x0, 0, x0 + size * 0.5)  # top sheen
h.add_color_stop_rgba(0, 1, 1, 1, 0.22)
h.add_color_stop_rgba(1, 1, 1, 1, 0.0)
c.set_source(h)
c.paint()
c.restore()

# Shield
cx, top, bottom, half = 512, 228, 812, 250
c.move_to(cx, top)
c.curve_to(cx + half * 0.55, top + 55, cx + half * 0.85, top + 70, cx + half, top + 72)
c.line_to(cx + half, 470)
c.curve_to(cx + half, 640, cx + 120, 760, cx, bottom)
c.curve_to(cx - 120, 760, cx - half, 640, cx - half, 470)
c.line_to(cx - half, top + 72)
c.curve_to(cx - half * 0.85, top + 70, cx - half * 0.55, top + 55, cx, top)
c.close_path()
c.set_source_rgb(1, 1, 1)
c.fill()

# Two arrows (download / upload) in the shield
blue = cairo.LinearGradient(0, 330, 0, 700)
blue.add_color_stop_rgb(0, 0.20, 0.58, 1.00)
blue.add_color_stop_rgb(1, 0.22, 0.30, 0.88)
c.set_source(blue)
c.set_line_width(46)
c.set_line_cap(cairo.LINE_CAP_ROUND)
c.set_line_join(cairo.LINE_JOIN_ROUND)
# down arrow (left)
lx = 440
c.move_to(lx, 360); c.line_to(lx, 640); c.stroke()
c.move_to(lx - 70, 570); c.line_to(lx, 640); c.line_to(lx + 70, 570); c.stroke()
# up arrow (right)
rx = 584
c.move_to(rx, 640); c.line_to(rx, 360); c.stroke()
c.move_to(rx - 70, 430); c.line_to(rx, 360); c.line_to(rx + 70, 430); c.stroke()

surface.write_to_png("Resources/AppIcon.png")
print("Resources/AppIcon.png written")
