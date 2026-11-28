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
    """يولّد أيقونة التطبيق (Bayan Studios) من app_icon.png: legacy + adaptive."""
    src = ROOT / "app_icon.png"
    if not src.exists():
        print("warning: app_icon.png غير موجود، سيبقى الرمز الافتراضي")
        return
    try:
        from PIL import Image, ImageDraw
    except ImportError:
        print("warning: Pillow غير مثبّت، سيبقى الرمز الافتراضي")
        return

    res = ANDROID / "app" / "src" / "main" / "res"
    logo = Image.open(src).convert("RGBA")
    densities = {"mdpi": 1.0, "hdpi": 1.5, "xhdpi": 2.0, "xxhdpi": 3.0, "xxxhdpi": 4.0}
    for name, ratio in densities.items():
        folder = res / f"mipmap-{name}"
        folder.mkdir(parents=True, exist_ok=True)
        legacy = int(48 * ratio)
        # أيقونة قديمة (أندرويد < 8): مربع مستدير فاتح + الشعار
        big = legacy * 4
        tile = Image.new("RGBA", (big, big), (0, 0, 0, 0))
        ImageDraw.Draw(tile).rounded_rectangle(
            (0, 0, big - 1, big - 1), radius=int(big * 0.22), fill=BG_COLOR
        )
        mark = logo.resize((int(big * 0.84), int(big * 0.84)), Image.LANCZOS)
        off0 = (big - mark.width) // 2
        tile.paste(mark, (off0, off0), mark)
        tile.resize((legacy, legacy), Image.LANCZOS).save(folder / "ic_launcher.png")
        # الأيقونة الأمامية للـ adaptive: 108dp، والشعار داخل المنطقة الآمنة (~66dp)
        canvas = int(108 * ratio)
        inner = int(66 * ratio)
        fg = Image.new("RGBA", (canvas, canvas), (0, 0, 0, 0))
        small = logo.resize((inner, inner), Image.LANCZOS)
        off = (canvas - inner) // 2
        fg.paste(small, (off, off), small)
        fg.save(folder / "ic_launcher_foreground.png")

    anydpi = res / "mipmap-anydpi-v26"
    anydpi.mkdir(parents=True, exist_ok=True)
    xml = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@color/ic_launcher_background"/>\n'
        '    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>\n'
        '</adaptive-icon>\n'
    )
    (anydpi / "ic_launcher.xml").write_text(xml, encoding="utf-8")
    (anydpi / "ic_launcher_round.xml").write_text(xml, encoding="utf-8")

    values = res / "values"
    values.mkdir(parents=True, exist_ok=True)
    (values / "ic_launcher_colors.xml").write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        "<resources>\n"
        '    <color name="ic_launcher_background">#F4F8FF</color>\n'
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
