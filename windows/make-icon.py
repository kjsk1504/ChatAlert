# ChatAlert.ico 를 만든다 — 둥근 사각형 위에 Windows 기호 글꼴의 종 모양 (실행 파일·설치 아이콘)
# 사용: python3 make-icon.py   (windows 폴더에서)
import os
from PIL import Image, ImageDraw, ImageFont

FONT = next(p for p in (r"C:\Windows\Fonts\SegoeIcons.ttf", r"C:\Windows\Fonts\segmdl2.ttf") if os.path.exists(p))
BELL = "\uEA8F"


def draw(size: int) -> Image.Image:
    s = size * 4  # 크게 그려 줄여서 가장자리를 부드럽게
    im = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    # 앱 강조색들(카카오 노랑 → 메일 주황) 사이의 주황 계열 바탕
    top, bottom = (255, 168, 64), (255, 106, 61)
    grad = Image.new("RGBA", (s, s))
    for y in range(s):
        t = y / (s - 1)
        grad.paste(tuple(int(a + (b - a) * t) for a, b in zip(top, bottom)) + (255,), (0, y, s, y + 1))
    mask = Image.new("L", (s, s), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, s - 1, s - 1), radius=int(s * 0.22), fill=255)
    im.paste(grad, (0, 0), mask)
    font = ImageFont.truetype(FONT, int(s * 0.62))
    box = d.textbbox((0, 0), BELL, font=font)
    w, h = box[2] - box[0], box[3] - box[1]
    d.text(((s - w) / 2 - box[0], (s - h) / 2 - box[1]), BELL, font=font, fill=(255, 255, 255, 255))
    return im.resize((size, size), Image.LANCZOS)


sizes = [16, 20, 24, 32, 40, 48, 64, 128, 256]
images = [draw(n) for n in sizes]
images[-1].save("ChatAlert.ico", sizes=[(n, n) for n in sizes], append_images=images[:-1])
images[-1].save(os.path.join(os.environ.get("ICON_PREVIEW_DIR", "."), "ChatAlert-preview.png"))
print("ChatAlert.ico 만듦")
