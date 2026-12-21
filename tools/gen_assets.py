"""Generates Anikio's navigation icons, logo, LiveArea and bubble images with Pillow.
Icons are white-on-transparent so the app can tint them with the theme accent."""
import math, os
from PIL import Image, ImageDraw, ImageFont, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "source")
ICONS = os.path.join(SRC, "assets", "icons")
IMAGES = os.path.join(SRC, "assets", "images")
BOLD = os.path.join(SRC, "robboto.ttf")
S = 4  # supersampling
N = 28  # icon size
W = (255, 255, 255, 255)


def canvas(n=N):
    img = Image.new("RGBA", (n * S, n * S), (0, 0, 0, 0))
    return img, ImageDraw.Draw(img)


def save(img, name, n=N):
    img.resize((n, n), Image.LANCZOS).save(os.path.join(ICONS, name))


def stroke(n=N):
    return int(2.4 * S)


def icon_library():
    img, d = canvas()
    s = stroke()
    # anime / video collection: stacked cinema card + play triangle
    d.line([6 * S, 4 * S, 22 * S, 4 * S], fill=W, width=s)
    d.rounded_rectangle([3 * S, 8 * S, 25 * S, 24 * S], radius=3 * S, outline=W, width=s)
    d.polygon([(11.5 * S, 12 * S), (11.5 * S, 20 * S), (18.5 * S, 16 * S)], fill=W)
    save(img, "nav_library.png")


def icon_check():
    img, d = canvas(24)
    s = int(2.6 * S)
    # crisp downloaded checkmark inside subtle ring
    d.ellipse([2 * S, 2 * S, 22 * S, 22 * S], outline=W, width=int(2.0 * S))
    d.line([7 * S, 12.5 * S, 10.5 * S, 16 * S, 17 * S, 8.5 * S], fill=W, width=s, joint="curve")
    save(img, "check.png", 24)


def icon_video():
    img, d = canvas(24)
    s = int(2.0 * S)
    d.rounded_rectangle([2 * S, 4 * S, 22 * S, 20 * S], radius=3 * S, outline=W, width=s)
    d.polygon([(9.5 * S, 8.5 * S), (9.5 * S, 15.5 * S), (16 * S, 12 * S)], fill=W)
    save(img, "video.png", 24)


def icon_folder():
    img, d = canvas(24)
    s = int(2.0 * S)
    d.polygon([(2 * S, 5 * S), (9.5 * S, 5 * S), (12 * S, 8 * S), (22 * S, 8 * S), (22 * S, 19 * S), (2 * S, 19 * S)], outline=W, width=s)
    save(img, "folder.png", 24)


def icon_updates():
    img, d = canvas()
    s = stroke()
    d.arc([6 * S, 4 * S, 22 * S, 20 * S], 180, 360, fill=W, width=s)
    d.line([6 * S + s // 2, 12 * S, 6 * S + s // 2, 19 * S], fill=W, width=s)
    d.line([22 * S - s // 2, 12 * S, 22 * S - s // 2, 19 * S], fill=W, width=s)
    d.line([4 * S, 20 * S, 24 * S, 20 * S], fill=W, width=s)
    d.ellipse([11 * S, 21 * S, 17 * S, 26 * S], fill=W)
    d.ellipse([12.5 * S, 1.5 * S, 15.5 * S, 4.5 * S], fill=W)
    save(img, "nav_updates.png")


def icon_history():
    img, d = canvas()
    s = stroke()
    d.ellipse([3 * S, 3 * S, 25 * S, 25 * S], outline=W, width=s)
    d.line([14 * S, 8 * S, 14 * S, 14.5 * S], fill=W, width=s)
    d.line([14 * S, 14 * S, 18.5 * S, 17 * S], fill=W, width=s)
    save(img, "nav_history.png")


def icon_browse():
    img, d = canvas()
    s = stroke()
    d.ellipse([3 * S, 3 * S, 25 * S, 25 * S], outline=W, width=s)
    c = 14 * S
    d.polygon([(c + 5 * S, c - 5 * S), (c + 1.8 * S, c + 1.8 * S), (c - 5 * S, c + 5 * S), (c - 1.8 * S, c - 1.8 * S)], fill=W)
    d.ellipse([c - 1.6 * S, c - 1.6 * S, c + 1.6 * S, c + 1.6 * S], fill=(0, 0, 0, 0))
    save(img, "nav_browse.png")


def icon_extensions():
    img, d = canvas()
    s = stroke()
    # puzzle piece
    d.rounded_rectangle([4 * S, 8 * S, 20 * S, 24 * S], radius=2 * S, outline=W, width=s)
    d.ellipse([9 * S, 3 * S, 15 * S, 9 * S], fill=W)
    d.ellipse([18 * S, 13 * S, 24 * S, 19 * S], fill=W)
    save(img, "nav_extensions.png")


def icon_downloads():
    img, d = canvas()
    s = stroke()
    d.line([14 * S, 3 * S, 14 * S, 17 * S], fill=W, width=s)
    d.line([8 * S, 11.5 * S, 14 * S, 17.5 * S], fill=W, width=s)
    d.line([20 * S, 11.5 * S, 14 * S, 17.5 * S], fill=W, width=s)
    d.line([4 * S, 19 * S, 4 * S, 24 * S], fill=W, width=s)
    d.line([24 * S, 19 * S, 24 * S, 24 * S], fill=W, width=s)
    d.line([4 * S, 24 * S, 24 * S, 24 * S], fill=W, width=s)
    save(img, "nav_downloads.png")


def icon_import():
    img, d = canvas()
    s = stroke()
    d.polygon([(3 * S, 7 * S), (11 * S, 7 * S), (13.5 * S, 10 * S), (25 * S, 10 * S), (25 * S, 23 * S), (3 * S, 23 * S)], outline=W, width=s)
    d.line([14 * S, 13 * S, 14 * S, 20 * S], fill=W, width=s)
    d.line([10.5 * S, 16.5 * S, 17.5 * S, 16.5 * S], fill=W, width=s)
    save(img, "nav_import.png")


def icon_more():
    img, d = canvas()
    # gear
    c, r_out, r_in = 14 * S, 11 * S, 7.5 * S
    pts = []
    teeth = 8
    for i in range(teeth * 4):
        a = i / (teeth * 4) * 2 * math.pi
        r = r_out if (i % 4) in (0, 1) else r_in
        pts.append((c + math.cos(a) * r, c + math.sin(a) * r))
    d.polygon(pts, fill=W)
    d.ellipse([c - 4 * S, c - 4 * S, c + 4 * S, c + 4 * S], fill=(0, 0, 0, 0))
    save(img, "nav_more.png")


def gradient(size, c1, c2):
    w, h = size
    img = Image.new("RGBA", size)
    px = img.load()
    for y in range(h):
        for x in range(w):
            t = (x / w * 0.6 + y / h * 0.4)
            px[x, y] = tuple(int(c1[i] + (c2[i] - c1[i]) * t) for i in range(3)) + (255,)
    return img


ACCENT1 = (44, 134, 232)
ACCENT2 = (94, 42, 184)
BG = (14, 16, 30)


def mark_figure(size):
    """Anikio's emblem: a rounded cinema screen frame with a crisp play triangle and subtle film-frame notches."""
    big = size * S
    u = big / 100.0
    pad = int(6 * u)
    img = Image.new("RGBA", (big + 2 * pad, big + 2 * pad), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    line = max(2, int(4.8 * u))
    dark = (22, 24, 54, 255)

    def P(*pts):
        return [(x * u + pad, y * u + pad) for x, y in pts]

    def box(x0, y0, x1, y1):
        return [x0 * u + pad, y0 * u + pad, x1 * u + pad, y1 * u + pad]

    # Rounded cinema screen
    d.rounded_rectangle(box(12, 18, 88, 82), radius=int(16 * u), fill=dark, outline=W, width=line)
    # Crisp centered play triangle
    d.polygon(P((40, 34), (40, 66), (68, 50)), fill=W)
    # Film-strip accent dots along top/bottom rim
    for x in (26, 50, 74):
        d.ellipse(box(x - 2.2, 24 - 2.2, x + 2.2, 24 + 2.2), fill=(150, 210, 255, 220))
        d.ellipse(box(x - 2.2, 76 - 2.2, x + 2.2, 76 + 2.2), fill=(150, 210, 255, 220))
    img = img.crop(img.getbbox())
    return img.resize((max(1, img.width // S), max(1, img.height // S)), Image.LANCZOS)


def fit_figure(box_size, max_radius=None, fill=0.8):
    """Scales the figure so it fills `fill` of a square box (or, with max_radius, so that no opaque pixel is farther
    than max_radius from the center: the Vita masks icon0 with a circle) and returns it with its offset."""
    ref = mark_figure(200)
    scale = box_size * fill / max(ref.size)
    if max_radius:
        a = ref.getchannel("A").load()
        w, h = ref.size
        far = max(math.hypot(x - w / 2, y - h / 2) for y in range(0, h, 2) for x in range(0, w, 2) if a[x, y] > 40)
        scale = min(scale, max_radius / far)
    fig = mark_figure(max(8, int(200 * scale)))
    return fig, ((box_size - fig.width) // 2, (box_size - fig.height) // 2)


def mascot_mark(size):
    """Rounded square in the accent gradient with the figure centered inside (in-app logos)"""
    img = Image.new("RGBA", (size * S, size * S), (0, 0, 0, 0))
    mask = Image.new("L", img.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, img.width - 1, img.height - 1], radius=int(img.width * 0.24), fill=255)
    img.paste(gradient(img.size, ACCENT1, ACCENT2), (0, 0), mask)
    img = img.resize((size, size), Image.LANCZOS)
    fig, (x, y) = fit_figure(size, fill=0.84)
    img.alpha_composite(fig, (x, y))
    return img


TITLE_FONT = os.path.join(ROOT, "tools", "fonts", "Fredoka.ttf")  # SIL OFL 1.1, see tools/fonts/OFL-Fredoka.txt


def text_img(text, size, color=W, weight="Bold"):
    """Title text in Fredoka (rounded, manga-friendly); falls back to the app's Roboto Bold"""
    try:
        font = ImageFont.truetype(TITLE_FONT, size * S)
        font.set_variation_by_name(weight)
    except Exception:
        font = ImageFont.truetype(BOLD, size * S)
    bbox = font.getbbox(text)
    img = Image.new("RGBA", (bbox[2] + 4 * S, bbox[3] + 4 * S), (0, 0, 0, 0))
    ImageDraw.Draw(img).text((2 * S, 0), text, font=font, fill=color)
    img = img.crop(img.getbbox()) if img.getbbox() else img
    img = img.resize((max(1, img.width // S), max(1, img.height // S)), Image.LANCZOS)
    return img


def logo(width, height, path, mark=None):
    img = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    mark_size = mark or int(height * 0.8)
    m = mascot_mark(mark_size)
    t = text_img("Anikio", int(height * 0.55))
    total = mark_size + 18 + t.width
    x = (width - total) // 2
    img.paste(m, (x, (height - mark_size) // 2), m)
    img.paste(t, (x + mark_size + 18, (height - t.height) // 2), t)
    img.save(path)


def livearea():
    sce = os.path.join(SRC, "sce_sys")
    # bubble icon 128x128: the Vita shows it inside a circle, so the background fills the square and the figure
    # stays inside the inscribed circle, centered on its real outline
    icon = gradient((128, 128), ACCENT1, ACCENT2).convert("RGBA")
    fig, (x, y) = fit_figure(128, max_radius=55, fill=0.86)
    icon.alpha_composite(fig, (x, y))
    icon.convert("P", palette=Image.ADAPTIVE, colors=255).save(os.path.join(sce, "icon0.png"))

    # LiveArea "a1": background 840x500 with the start gate (280x158) drawn by the system in its middle
    # (x 280-560, y 171-329), so the background keeps that band free: title on top, tagline below
    W_, H_ = 840, 500
    la = gradient((W_, H_), (18, 24, 52), (10, 12, 24)).convert("RGBA")
    deco = Image.new("RGBA", la.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(deco)
    for i in range(16):
        x = 60 * i - 40
        d.line([x, H_, x + 300, 0], fill=(255, 255, 255, 12), width=2)
    # soft glow behind the gate so it reads as the centerpiece
    glow = Image.new("RGBA", la.size, (0, 0, 0, 0))
    ImageDraw.Draw(glow).rounded_rectangle([262, 156, 578, 344], radius=30, fill=ACCENT1 + (120,))
    glow = glow.filter(ImageFilter.GaussianBlur(26))
    la = Image.alpha_composite(Image.alpha_composite(la, deco), glow)
    # top band: the name, centered (the mascot is on the gate below)
    t = text_img("Anikio", 84)
    la.alpha_composite(t, ((W_ - t.width) // 2, 86 - t.height // 2))
    # bottom band: tagline, centered
    sub = text_img("Anime player for PS Vita", 30, (204, 224, 255, 255), "Medium")
    la.alpha_composite(sub, ((W_ - sub.width) // 2, 410 - sub.height // 2))
    la.convert("P", palette=Image.ADAPTIVE, colors=255).save(os.path.join(sce, "livearea", "contents", "bg.png"))

    # start gate 280x158: gradient card with the mascot centered (the name is already on the background)
    st = gradient((280, 158), ACCENT1, ACCENT2).convert("RGBA")
    fig, _ = fit_figure(132, fill=1.0)
    st.alpha_composite(fig, ((280 - fig.width) // 2, (158 - fig.height) // 2))
    st.convert("P", palette=Image.ADAPTIVE, colors=255).save(os.path.join(sce, "livearea", "contents", "startup.png"))


def main():
    for fn in [icon_library, icon_updates, icon_history, icon_browse, icon_extensions, icon_downloads, icon_import, icon_more,
               icon_check, icon_video, icon_folder]:
        fn()
    # splash logo keeps NOBORU's 666x172 slot so index.lua math stays valid
    logo(666, 172, os.path.join(IMAGES, "logo.png"), mark=150)
    livearea()
    print("assets generated")


if __name__ == "__main__":
    main()
