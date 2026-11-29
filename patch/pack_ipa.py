"""Собирает DELTARUNE.ipa: движок из GitHub Actions + данные игры в Payload/DELTARUNE.app/games/.

    python pack_ipa.py <DELTARUNE_app.zip> <папка ios_games> <выход.ipa> [launcher.html] [версия]

IPA — обычный zip. Права доступа (исполняемый бит движка) переносим из архива GitHub как есть.
Лаунчер (launcher.html) и номер версии (idelta_version.txt) кладутся в корень бандла — их читает arch.mm.
"""
import os
import plistlib
import sys
import zipfile

app_zip, games_dir, out_ipa = sys.argv[1:4]
# games_dir = "-" — публичная сборка без файлов игры: лаунчер скачает их с сервера после входа через Steam
if games_dir == "-":
    games_dir = None
launcher = sys.argv[4] if len(sys.argv) > 4 else None
version = sys.argv[5] if len(sys.argv) > 5 else ""
APP = "Payload/DELTARUNE.app/"
# Значки на выбор (UIApplication setAlternateIconName): patch/icons/AltIcon-<имя>@2x.png и т.д. -> в корень бандла
ICONS_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "icons")
ALT_ICONS = sorted({f.split("@")[0].split("-83.5")[0][len("AltIcon-"):] for f in os.listdir(ICONS_DIR)
                    if f.startswith("AltIcon-")}) if os.path.isdir(ICONS_DIR) else []
# IDELTA_XP=1 — iDelta XP, сборка для проверки экспериментальных функций: своё приложение рядом с основными
XP = os.environ.get("IDELTA_XP") == "1"
STORE_EXT = {".ogg", ".dat", ".png"}  # уже сжатое — не тратим время

with zipfile.ZipFile(app_zip) as src, zipfile.ZipFile(out_ipa, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as dst:
    n_app = 0
    for info in src.infolist():
        # ditto --keepParent кладёт всё в DELTARUNE.app/...
        name = info.filename
        if not name.startswith("DELTARUNE.app/"):
            continue
        if name.startswith("DELTARUNE.app/games/"):
            continue  # данные пустого шаблона, если вдруг есть
        new = zipfile.ZipInfo("Payload/" + name, date_time=info.date_time)
        new.external_attr = info.external_attr
        new.create_system = 3  # unix — чтобы iOS видела права
        new.compress_type = zipfile.ZIP_STORED if name.endswith("/") else zipfile.ZIP_DEFLATED
        data = src.read(info) if not name.endswith("/") else b""
        if name == "DELTARUNE.app/Info.plist":
            pl = plistlib.loads(data)
            fmt = plistlib.FMT_BINARY if data.startswith(b"bplist") else plistlib.FMT_XML
            if XP:
                pl["CFBundleIdentifier"] = "com.nullfmc.deltarune.xp"
                pl["CFBundleDisplayName"] = pl["CFBundleName"] = "iDelta XP"
            # номер версии в самом приложении (виден в TrollStore и «Хранилище»): v61 -> 61
            num = "".join(ch for ch in version if ch.isdigit())
            if num:
                pl["CFBundleShortVersionString"] = num
                pl["CFBundleVersion"] = num
            for key in ("CFBundleIcons", "CFBundleIcons~ipad"):
                icons = pl.setdefault(key, {})
                icons["CFBundleAlternateIcons"] = {n: {"CFBundleIconFiles": ["AltIcon-" + n], "UIPrerenderedIcon": False} for n in ALT_ICONS}
            data = plistlib.dumps(pl, fmt=fmt)
        dst.writestr(new, data)
        n_app += 1

    n_games = 0
    n_lower = 0
    all_targets = set()
    lower_links = []
    for root, _, files in (os.walk(games_dir) if games_dir else []):
        for f in files:
            path = os.path.join(root, f)
            rel = os.path.relpath(path, games_dir).replace(os.sep, "/")
            # Главы: chapterN_ios/... -> cN/games/... (их открывает arch.mm, подменяя путь к бандлу);
            # меню, общая музыка и переводы остаются в games/
            first, _, rest = rel.partition("/")
            if first.startswith("chapter") and first.endswith("_ios") and rest:
                target = APP + "c" + first[len("chapter"):-len("_ios")] + "/games/" + rest
            else:
                target = APP + "games/" + rel
            info = zipfile.ZipInfo(target)
            info.external_attr = 0o100644 << 16
            info.create_system = 3
            info.compress_type = zipfile.ZIP_STORED if os.path.splitext(f)[1].lower() in STORE_EXT else zipfile.ZIP_DEFLATED
            with open(path, "rb") as fh:
                dst.writestr(info, fh.read())
            n_games += 1
            all_targets.add(target)
            # GameMaker на iOS ищет файлы по имени в нижнем регистре, а файловая система iPhone различает
            # регистр: Flowerman_Arrangement.ogg не находился, и музыки боя не было. Рядом кладём ссылку
            # flowerman_arrangement.ogg -> Flowerman_Arrangement.ogg
            if f != f.lower():
                lower_links.append((target.rsplit("/", 1)[0] + "/" + f.lower(), f))

    for link_path, original in lower_links:
        if link_path in all_targets:
            continue  # такой файл строчными уже есть
        link = zipfile.ZipInfo(link_path)
        link.create_system = 3
        link.external_attr = 0o120777 << 16
        link.compress_type = zipfile.ZIP_STORED
        dst.writestr(link, original)
        n_lower += 1

    # В каждой главе — симлинк shared -> ../../games (общие mus/ и lang/ меню). Так путь к ним остаётся
    # внутри рабочей папки главы, и файловые функции GameMaker на iOS его не отсекают
    chapters = sorted({rel.split("/")[0] for rel in
                       (os.path.relpath(os.path.join(r, f), games_dir).replace(os.sep, "/")
                        for r, _, fs in (os.walk(games_dir) if games_dir else []) for f in fs)
                       if rel.split("/")[0].startswith("chapter") and rel.split("/")[0].endswith("_ios")})
    for ch in chapters:
        link = zipfile.ZipInfo(APP + "c" + ch[len("chapter"):-len("_ios")] + "/games/shared")
        link.create_system = 3
        link.external_attr = 0o120777 << 16  # симлинк; содержимое записи — путь назначения
        link.compress_type = zipfile.ZIP_STORED
        dst.writestr(link, "../../games")

    bg = os.path.join(os.path.dirname(launcher), "launcher_bg.jpg") if launcher else ""
    for name, data in (("launcher.html", open(launcher, "rb").read() if launcher else None),
                       ("launcher_bg.jpg", open(bg, "rb").read() if bg and os.path.exists(bg) else None),
                       ("idelta_version.txt", version.encode("utf-8") if version else None),
                       # ключ страницы обновлений — только в личную сборку (с файлами игры внутри)
                       ("idelta_update_key.txt", os.environ.get("IDELTA_UPDATE_KEY", "").encode("ascii")
                        if games_dir and os.environ.get("IDELTA_UPDATE_KEY") else None),
                       ("idelta_xp.txt", b"1" if XP else None)):
        if data is None:
            continue
        info = zipfile.ZipInfo(APP + name)
        info.external_attr = 0o100644 << 16
        info.create_system = 3
        info.compress_type = zipfile.ZIP_DEFLATED
        dst.writestr(info, data)

    for f in (sorted(os.listdir(ICONS_DIR)) if ALT_ICONS else []):
        info = zipfile.ZipInfo(APP + f)
        info.external_attr = 0o100644 << 16
        info.create_system = 3
        info.compress_type = zipfile.ZIP_STORED
        dst.writestr(info, open(os.path.join(ICONS_DIR, f), "rb").read())

    # фоны лаунчера по главам (launcher_bg_ch1.jpg …) — рядом с launcher.html
    if launcher:
        for f in sorted(os.listdir(os.path.dirname(launcher))):
            if (f.startswith("launcher_bg_ch") and f.endswith(".jpg")) or f.startswith("launcher_icon_"):
                info = zipfile.ZipInfo(APP + f)
                info.external_attr = 0o100644 << 16
                info.create_system = 3
                info.compress_type = zipfile.ZIP_STORED
                dst.writestr(info, open(os.path.join(os.path.dirname(launcher), f), "rb").read())

print(f"OK: {out_ipa} (движок: {n_app} записей, данные: {n_games} файлов, ссылок shared: {len(chapters)}, ссылок строчными: {n_lower})")
