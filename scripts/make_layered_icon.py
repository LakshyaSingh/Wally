"""Writes Resources/AppIcon.icon, the layered app icon (light, dark, clear and tinted styles).

Same drawing as make_icon.swift, split into layers. macOS adds the glass, shadows and rims itself.
Usage: python3 scripts/make_layered_icon.py   (from the project root)
Coordinates are those of make_icon.swift (1024 canvas, y up, body at 100...924), scaled so that the
body fills the whole canvas, which is what the .icon format expects.
"""
import json
from pathlib import Path

OUT = Path("Resources/AppIcon.icon")
K = 1024 / 824
BACK = "translate(460 600) rotate(9)"
FRONT = "translate(560 440) rotate(-5)"
FRONT_RECT = '<rect x="-283" y="-223" width="566" height="446" rx="86"/>'


def svg(name, card, shape, stops=None, axis=(0, 0, 0, 0), clip=False):
    defs, fill = "", "#fff"
    if stops:
        x1, y1, x2, y2 = axis
        defs += (f'<linearGradient id="g" gradientUnits="userSpaceOnUse" x1="{x1}" y1="{y1}" x2="{x2}" y2="{y2}">'
                 + "".join(f'<stop offset="{o}" stop-color="{c}" stop-opacity="{a}"/>' for o, c, a in stops)
                 + "</linearGradient>")
        fill = "url(#g)"
    if clip:
        defs += f'<clipPath id="c">{FRONT_RECT}</clipPath>'
    inner = f'<g fill="{fill}">{shape}</g>'
    if clip:
        inner = f'<g clip-path="url(#c)">{inner}</g>'
    (OUT / "Assets" / name).write_text(
        f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><defs>{defs}</defs>'
        f'<g transform="matrix({K:.6f} 0 0 {-K:.6f} {-100 * K:.4f} {924 * K:.4f})"><g transform="{card}">{inner}</g></g></svg>\n')


FAR = '<path d="M-303-243V-73Q-163 27-10-53Q163-133 303-48V-243Z"/>'
NEAR = '<path d="M-303-243V-143Q-113-183 30-103Q193-18 303-93V-243Z"/>'
SUN = '<circle cx="121" cy="85" r="80"/>'
BACK_RECT = '<rect x="-260" y="-205" width="520" height="410" rx="80"/>'

(OUT / "Assets").mkdir(parents=True, exist_ok=True)
svg("back-card.svg", BACK, BACK_RECT, [(0, "#ffc76b", 1), (.5, "#ff856b", 1), (1, "#ed4d8f", 1)], (-260, 205, 156, -205))
svg("front-card.svg", FRONT, FRONT_RECT)
svg("sun.svg", FRONT, SUN, [(0, "#ffed8c", 1), (1, "#ffad47", 1)], (41, 165, 201, 5))
svg("hill-far.svg", FRONT, FAR, [(0, "#b8faf2", .78), (1, "#66ccec", .62)], (0, 27, 0, -223), clip=True)
svg("hill-near.svg", FRONT, NEAR, [(0, "#4ddbcc", 1), (1, "#1a8cc7", 1)], (0, -13, 0, -223), clip=True)


def color(r, g, b, a=1):
    return f"display-p3:{r:.5f},{g:.5f},{b:.5f},{a:.5f}"


def layer(name, glass, **extra):
    return {"name": name, "image-name": f"{name}.svg", "glass": glass, **extra}


icon = {
    "fill-specializations": [
        {"value": {"linear-gradient": [color(.42, .46, 1), color(.15, .12, .52)]}},
        {"appearance": "dark", "value": {"linear-gradient": [color(.13, .12, .27), color(.035, .03, .085)]}},
    ],
    "groups": [   # front to back
        {
            "name": "picture",
            "layers": [layer("hill-near", True), layer("hill-far", False), layer("sun", True)],
            "shadow": {"kind": "neutral", "opacity": 0.2},
            "translucency": {"enabled": False, "value": 0.5},
        },
        {
            "name": "front",
            "layers": [layer("front-card", True, **{"fill-specializations": [
                {"value": {"solid": color(1, 1, 1, .30)}},
                {"appearance": "dark", "value": {"solid": color(.80, .82, 1, .20)}},
            ]})],
            "blur-material": 0.6,
            "shadow": {"kind": "neutral", "opacity": 0.6},
            "translucency": {"enabled": True, "value": 0.4},
        },
        {
            "name": "back",
            "layers": [layer("back-card", True)],
            "shadow": {"kind": "neutral", "opacity": 0.5},
            "translucency": {"enabled": False, "value": 0.5},
        },
    ],
    "supported-platforms": {"squares": ["macOS"]},
}
(OUT / "icon.json").write_text(json.dumps(icon, indent=2) + "\n")
print("Wrote", OUT)
