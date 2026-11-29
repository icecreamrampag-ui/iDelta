"""Пакет игры для сервера iDelta (Cloudflare R2): готовая портированная игра БЕЗ русификатора.

    python make_release.py <папка ios_games> <выходная папка> [версия]

Части (каждая — .tar.gz, распаковывается в Documents/iDelta_game на iPhone):
    music.tar.gz          games/mus/ — общая музыка (меняется редко)
    base.tar.gz           games/ без музыки — меню (game.ios), lang_en/, options.ini
    chapterN_code.tar.gz  cN/games/game.ios — код главы (меняется при каждом обновлении порта)
    chapterN.tar.gz       остальное в cN/games/ (звуки, ролики) + ссылка shared -> ../../games
Внутри tar сразу лежат ссылки: shared у глав и имена маленькими буквами для файлов с большими
(GameMaker на iOS ищет файлы по имени в нижнем регистре, а файловая система iPhone различает регистр).
Архивы детерминированные (без меток времени): одинаковые файлы -> одинаковый sha256, и лаунчер
при «Обновить игру» скачивает только изменившиеся части. Папка lang/ (русификатор) НЕ включается.
Рядом пишется manifest.json (версия, имя, размер, sha256, список файлов внутри каждой части).
"""
import gzip
import hashlib
import json
import os
import sys
import tarfile

games_dir, out_dir = sys.argv[1:3]
version = sys.argv[3] if len(sys.argv) > 3 else ""   # версия порта — лаунчер сравнивает её с установленной
os.makedirs(out_dir, exist_ok=True)


def open_tar(name):
    # gzip и записи tar без меток времени — повторная сборка тех же файлов даёт тот же архив
    gz = gzip.GzipFile(os.path.join(out_dir, name), "wb", compresslevel=6, mtime=0)
    return gz, tarfile.open(fileobj=gz, mode="w", format=tarfile.GNU_FORMAT)


def close_tar(gz, tar):
    tar.close()
    gz.close()


def clean(info):
    info.mtime = 0
    info.uid = info.gid = 0
    info.uname = info.gname = ""
    return info


def add_tree(tar, src_root, arc_root, include):
    """Файлы src_root (для которых include(rel) истинно) -> arc_root/..., плюс ссылки строчными именами"""
    names, links = set(), []
    for root, dirs, files in os.walk(src_root):
        dirs.sort()
        rel_root = os.path.relpath(root, src_root).replace(os.sep, "/")
        rel_root = "" if rel_root == "." else rel_root
        for f in sorted(files):
            rel = (rel_root + "/" + f) if rel_root else f
            if not include(rel):
                continue
            arc = arc_root + "/" + rel
            tar.add(os.path.join(root, f), arcname=arc, recursive=False, filter=clean)
            names.add(arc)
            if f != f.lower():
                links.append((arc.rsplit("/", 1)[0] + "/" + f.lower(), f))
    for link, target in links:
        if link not in names:
            symlink(tar, link, target)
    return len(names), len(links)


def symlink(tar, path, target):
    info = clean(tarfile.TarInfo(path))
    info.type = tarfile.SYMTYPE
    info.linkname = target
    tar.addfile(info)


chapters = sorted(d for d in os.listdir(games_dir) if d.startswith("chapter") and d.endswith("_ios"))
top_skip = set(chapters) | {"lang"}
parts = []


def make(name, what, fill):
    gz, tar = open_tar(name)
    n, l = fill(tar)
    close_tar(gz, tar)
    print(f"{name}: {n} файлов, {l} ссылок строчными")
    parts.append((name, what))


make("music.tar.gz", "games/mus",
     lambda tar: add_tree(tar, games_dir, "games", lambda r: r.startswith("mus/")))
make("base.tar.gz", "games",
     lambda tar: add_tree(tar, games_dir, "games",
                          lambda r: r.split("/")[0] not in top_skip and not r.startswith("mus/")))
for ch in chapters:
    num = ch[len("chapter"):-len("_ios")]
    src = os.path.join(games_dir, ch)
    make(f"chapter{num}_code.tar.gz", f"c{num} code",
         lambda tar: add_tree(tar, src, f"c{num}/games", lambda r: r == "game.ios"))

    def chapter_assets(tar, src=src, num=num):
        res = add_tree(tar, src, f"c{num}/games", lambda r: r != "game.ios")
        symlink(tar, f"c{num}/games/shared", "../../games")
        return res
    make(f"chapter{num}.tar.gz", f"c{num}", chapter_assets)

manifest = {"version": version, "files": []}
for name, what in parts:
    path = os.path.join(out_dir, name)
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for block in iter(lambda: fh.read(1 << 20), b""):
            h.update(block)
    # что внутри: файлы с размерами и ссылки — по ним лаунчер проверяет установленную игру («Проверить и починить»)
    entries, links = {}, []
    with tarfile.open(path, "r:gz") as tar:
        for m in tar.getmembers():
            if m.issym():
                links.append(m.name)
            elif m.isfile():
                entries[m.name] = m.size
    manifest["files"].append({"name": name, "size": os.path.getsize(path), "sha256": h.hexdigest(), "contains": what,
                              "entries": entries, "links": links})
with open(os.path.join(out_dir, "manifest.json"), "w", encoding="utf-8") as fh:
    json.dump(manifest, fh, ensure_ascii=False, separators=(",", ":"))
total = sum(f["size"] for f in manifest["files"])
print(f"всего: {total / 1048576:.0f} МБ в {len(parts)} частях, версия {version or '-'}")
