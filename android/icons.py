"""Generate launcher icons for the Serambi Android shell from the panel icon."""
import os
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
# Shipped with the repo, so a fresh clone can build without any local assets.
SRC = os.environ.get("SERAMBI_ICON") or os.path.join(HERE, "..", "assets", "icon-512.png")
RES = os.path.join(HERE, "res")

# (folder, px) for a 48dp launcher icon
DENSITIES = [
    ("mipmap-mdpi", 48),
    ("mipmap-hdpi", 72),
    ("mipmap-xhdpi", 96),
    ("mipmap-xxhdpi", 144),
    ("mipmap-xxxhdpi", 192),
]

img = Image.open(SRC).convert("RGB")
for folder, px in DENSITIES:
    out = os.path.join(RES, folder)
    os.makedirs(out, exist_ok=True)
    img.resize((px, px), Image.LANCZOS).save(os.path.join(out, "ic_launcher.png"))
    print(f"{folder}/ic_launcher.png {px}x{px}")
