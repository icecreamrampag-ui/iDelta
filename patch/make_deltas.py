"""Маленькие обновления глав: разница (xdelta) между game.ios прошлых версий и новой.

    python make_deltas.py <история> <папка ios_games> <версия> <выход deltas> <manifest.json> <xdelta3.exe>

Файл главы (game.ios) — это и код, и вся графика: при любом изменении патча порта меняются все шесть, вместе
~335 МБ. Разница с прошлой версией — 1–2 МБ на главу. В истории (release/history/<версия>/chapterN.ios) лежат
главы последних версий; для каждой из трёх предыдущих пишется deltas/<было>/chapterN.xdelta, а в manifest.json
у части chapterN_code.tar.gz — «delta»: {было: {path, size, from, to}} (sha256 старого и нового game.ios).
Телефон берёт разницу, если его game.ios совпадает с «from», иначе качает часть целиком.
"""
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys

history, games, version, out_dir, manifest_path, xdelta = sys.argv[1:7]
KEEP = 4          # версий в истории
FROM_LAST = 3     # от скольких прошлых версий делать разницу


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for block in iter(lambda: fh.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def vnum(v):
    return int(re.sub(r"\D", "", v) or 0)


new = {f"chapter{n}": os.path.join(games, f"chapter{n}_ios", "game.ios") for n in range(1, 6)}
new_sha = {k: sha256(p) for k, p in new.items()}
os.makedirs(history, exist_ok=True)
prev = sorted((d for d in os.listdir(history) if vnum(d) < vnum(version)), key=vnum, reverse=True)[:FROM_LAST]

with open(manifest_path, encoding="utf-8") as fh:
    manifest = json.load(fh)
total = 0
for old in prev:
    for name, path in new.items():
        src = os.path.join(history, old, name + ".ios")
        if not os.path.exists(src):
            continue
        src_sha = sha256(src)
        if src_sha == new_sha[name]:
            continue   # глава не менялась — часть и так не скачается
        rel = f"deltas/{old}/{name}.xdelta"
        dst = os.path.join(out_dir, old, name + ".xdelta")
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        subprocess.run([xdelta, "-e", "-f", "-A", "-S", "none", "-B", "536870912", "-s", src, path, dst], check=True)
        size = os.path.getsize(dst)
        total += size
        for part in manifest["files"]:
            if part["name"] == f"{name}_code.tar.gz":
                part.setdefault("delta", {})[old] = {"path": rel, "size": size, "from": src_sha, "to": new_sha[name]}
        print(f"{old} -> {version} {name}: {size / 1048576:.2f} МБ")
with open(manifest_path, "w", encoding="utf-8") as fh:
    json.dump(manifest, fh, ensure_ascii=False, separators=(",", ":"))

# новая версия — в историю, старые — прочь
dst_dir = os.path.join(history, version)
os.makedirs(dst_dir, exist_ok=True)
for name, path in new.items():
    shutil.copyfile(path, os.path.join(dst_dir, name + ".ios"))
for old in sorted(os.listdir(history), key=vnum)[:-KEEP]:
    shutil.rmtree(os.path.join(history, old), ignore_errors=True)
print(f"разниц: {total / 1048576:.1f} МБ от {', '.join(prev) or '—'}")
