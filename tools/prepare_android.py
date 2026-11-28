from __future__ import annotations

import re
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ANDROID = ROOT / "android"
APP_PACKAGE = "com.bynbuild.app"
APP_LABEL = "bynBuild"
BG_COLOR = (244, 248, 255, 255)  # خلفية الأيقونة (#F4F8FF)
BG_HEX = "#F4F8FF"

QUERIES_BLOCK = """    <queries>
        <intent>
            <action android:name="android.intent.action.VIEW" />
            <data android:scheme="https" />
        </intent>
    </queries>
"""


def patch_app_build() -> None:
    path = ANDROID / "app" / "build.gradle.kts"
    kts = path.exists()
    if not kts:
        path = ANDROID / "app" / "build.gradle"
    if not path.exists():
        raise RuntimeError("Flutter لم ينشئ app/build.gradle(.kts)")

    text = path.read_text(encoding="utf-8")
    if kts:
        text = re.sub(r'namespace\s*=\s*"[^"]+"', f'namespace = "{APP_PACKAGE}"', text, count=1)
        text = re.sub(r'applicationId\s*=\s*"[^"]+"', f'applicationId = "{APP_PACKAGE}"', text, count=1)
        text = re.sub(r"minSdk\s*=\s*[^\n]+", "minSdk = 24", text, count=1)
        text = re.sub(r"minSdkVersion\s+[^\n]+", "minSdkVersion 24", text, count=1)
    else:
        text = re.sub(r"namespace\s*[= ]\s*[\"'][^\"']+[\"']", f'namespace "{APP_PACKAGE}"', text, count=1)
        text = re.sub(r"applicationId\s*(?:=\s*)?[\"'][^\"']+[\"']", f'applicationId "{APP_PACKAGE}"', text, count=1)
        text = re.sub(r"minSdkVersion\s+[^\n]+", "minSdkVersion 24", text, count=1)
        text = re.sub(r"minSdk\s*=\s*[^\n]+", "minSdk 24", text, count=1)
    path.write_text(text, encoding="utf-8")


def patch_manifest() -> None:
    path = ANDROID / "app" / "src" / "main" / "AndroidManifest.xml"
    if not path.exists():
        raise RuntimeError("AndroidManifest.xml مفقود")
    text = path.read_text(encoding="utf-8")
    text = re.sub(r'android:label="[^"]*"', f'android:label="{APP_LABEL}"', text, count=1)

    application = re.search(r"<application\b", text)
    if not application:
        raise RuntimeError("application tag مفقود")

    permissions = [
        '<uses-permission android:name="android.permission.INTERNET"/>',
        '<uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE" android:maxSdkVersion="28"/>',
        '<uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES"/>',
    ]
    missing = [p for p in permissions if p not in text]
    if missing:
        block = "\n    " + "\n    ".join(missing) + "\n"
        text = text[: application.start()] + block + text[application.start() :]

    if 'android:scheme="https"' not in text:
        app_match = re.search(r"<application\b", text)
        if app_match:
            text = text[: app_match.start()] + QUERIES_BLOCK + text[app_match.start() :]

    # أيقونة التطبيق + الدائرية (أندرويد 7.1)
    if "android:icon=" in text:
        text = re.sub(r'android:icon="[^"]*"', 'android:icon="@mipmap/ic_launcher"', text, count=1)
    else:
        text = text.replace("<application", '<application android:icon="@mipmap/ic_launcher"', 1)
    if "android:roundIcon=" in text:
        text = re.sub(r'android:roundIcon="[^"]*"', 'android:roundIcon="@mipmap/ic_launcher_round"', text, count=1)
    else:
        text = text.replace("<application", '<application android:roundIcon="@mipmap/ic_launcher_round"', 1)

    if "android:allowBackup=" in text:
        text = re.sub(r'android:allowBackup="[^"]*"', 'android:allowBackup="false"', text, count=1)
    else:
        text = text.replace("<application", '<application android:allowBackup="false"', 1)

    path.write_text(text, encoding="utf-8")


def install_native_sources() -> None:
    kotlin_root = ANDROID / "app" / "src" / "main" / "kotlin"
    kotlin_root.mkdir(parents=True, exist_ok=True)
    for old in kotlin_root.rglob("MainActivity.kt"):
        old.unlink()
    target = kotlin_root / "com" / "bynbuild" / "app" / "MainActivity.kt"
    target.parent.mkdir(parents=True, exist_ok=True)
    source = ROOT / "MainActivity.kt"
    if not source.exists():
        raise RuntimeError("MainActivity.kt غير موجود في جذر المشروع")
    shutil.copy2(source, target)


def install_launcher_icon() -> None:
    """يولّد أيقونة متوافقة مع كل هواتف أندرويد (API 24+):
    - legacy مربعة + legacy دائرية (أندرويد 7.x)
    - adaptive (أندرويد 8+) والشعار كله داخل المنطقة الآمنة الدائرية (66dp)
      فلا يُقص مع أي قناع (دائرة، squircle، مربع مستدير، قطرة)
    - monochrome للأيقونات المتناسقة مع ثيم النظام (أندرويد 13+)
    """
    src = ROOT / "app_icon.png"
    if not src.exists():
        print("warning: app_icon.png غير موجود، سيبقى الرمز الافتراضي")
        return
    try:
        from PIL import Image, ImageChops, ImageDraw
    except ImportError:
        print("warning: Pillow غير مثبّت، سيبقى الرمز الافتراضي")
        return

    res = ANDROID / "app" / "src" / "main" / "res"
    logo = Image.open(src).convert("RGBA")

    # 1) اقتصّ الشعار على حدود محتواه الفعلي
    alpha = logo.getchannel("A").point(lambda v: 255 if v > 8 else 0)
    bbox = alpha.getbbox()
    if bbox:
        logo = logo.crop(bbox)
    w, h = logo.size
    # أبعد نقطة معتمة عن المركز (نصف القطر الفعلي للمحتوى)
    a = logo.getchannel("A")
    px = a.load()
    cx, cy = w / 2, h / 2
    max_r = 1.0
    step = max(1, min(w, h) // 256)
    for y in range(0, h, step):
        for x in range(0, w, step):
            if px[x, y] > 8:
                d = ((x - cx) ** 2 + (y - cy) ** 2) ** 0.5
                if d > max_r:
                    max_r = d

    # 2) monochrome: الظلام = معتم (الأبيض يصبح شفافاً)
    r, g, b, al = logo.split()
    darkness = ImageChops.invert(r)  # 255-R: الكحلي/الأزرق معتم، الأبيض شفاف
    mono_alpha = ImageChops.multiply(darkness, al)
    mono_alpha = mono_alpha.point(lambda v: 0 if v < 24 else min(255, int(v * 1.35)))
    mono = Image.new("RGBA", logo.size, (0, 0, 0, 0))
    mono.putalpha(mono_alpha)

    def fit_on_canvas(img, canvas: int, radius_px: float):
        """يضع img في مركز canvas بحيث أبعد نقطة تبعد radius_px عن المركز."""
        scale = radius_px / max_r
        nw, nh = max(1, round(img.width * scale)), max(1, round(img.height * scale))
        small = img.resize((nw, nh), Image.LANCZOS)
        out = Image.new("RGBA", (canvas, canvas), (0, 0, 0, 0))
        out.paste(small, ((canvas - nw) // 2, (canvas - nh) // 2), small)
        return out

    densities = {"mdpi": 1.0, "hdpi": 1.5, "xhdpi": 2.0, "xxhdpi": 3.0, "xxxhdpi": 4.0}
    for name, ratio in densities.items():
        folder = res / f"mipmap-{name}"
        folder.mkdir(parents=True, exist_ok=True)

        # --- legacy (أندرويد 7.x): مربع مستدير + دائرة ---
        legacy = round(48 * ratio)
        big = legacy * 4
        content_r = big * 0.40  # يبقى الشعار داخل الشكل حتى في الدائرة
        mark = fit_on_canvas(logo, big, content_r)

        square = Image.new("RGBA", (big, big), (0, 0, 0, 0))
        ImageDraw.Draw(square).rounded_rectangle(
            (0, 0, big - 1, big - 1), radius=int(big * 0.22), fill=BG_COLOR
        )
        square.alpha_composite(mark)
        square.resize((legacy, legacy), Image.LANCZOS).save(folder / "ic_launcher.png")

        circle = Image.new("RGBA", (big, big), (0, 0, 0, 0))
        ImageDraw.Draw(circle).ellipse((0, 0, big - 1, big - 1), fill=BG_COLOR)
        circle.alpha_composite(mark)
        circle.resize((legacy, legacy), Image.LANCZOS).save(folder / "ic_launcher_round.png")

        # --- adaptive: 108dp؛ المنطقة الآمنة = دائرة قطرها 66dp (نصف القطر 33dp)
        canvas = round(108 * ratio)
        safe_r = 31.0 * ratio  # هامش صغير داخل الـ 33dp
        sc = 4  # رسم بدقة أعلى ثم تصغير
        fg = fit_on_canvas(logo, canvas * sc, safe_r * sc).resize((canvas, canvas), Image.LANCZOS)
        fg.save(folder / "ic_launcher_foreground.png")
        fit_on_canvas(mono, canvas * sc, safe_r * sc).resize(
            (canvas, canvas), Image.LANCZOS
        ).save(folder / "ic_launcher_monochrome.png")

    anydpi = res / "mipmap-anydpi-v26"
    anydpi.mkdir(parents=True, exist_ok=True)
    xml = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@color/ic_launcher_background"/>\n'
        '    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>\n'
        '    <monochrome android:drawable="@mipmap/ic_launcher_monochrome"/>\n'
        "</adaptive-icon>\n"
    )
    (anydpi / "ic_launcher.xml").write_text(xml, encoding="utf-8")
    (anydpi / "ic_launcher_round.xml").write_text(xml, encoding="utf-8")

    values = res / "values"
    values.mkdir(parents=True, exist_ok=True)
    (values / "ic_launcher_colors.xml").write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        "<resources>\n"
        f'    <color name="ic_launcher_background">{BG_HEX}</color>\n'
        "</resources>\n",
        encoding="utf-8",
    )
    print("launcher icon generated")


def main() -> None:
    if not ANDROID.exists():
        raise SystemExit("android directory is missing; run flutter create first")
    patch_app_build()
    patch_manifest()
    install_native_sources()
    install_launcher_icon()
    print("bynBuild Android configuration prepared successfully.")


if __name__ == "__main__":
    main()
