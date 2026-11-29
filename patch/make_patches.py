"""Патчи «свои файлы Steam -> наш game.ios» для установки без входа через Steam.

    python make_patches.py <папка DELTARUNE из Steam> <папка ios_games> <выходная папка> <версия> <xdelta3.exe> [папка исходников сборки]

Для меню и каждой главы: xdelta3 (VCDIFF без вторичного сжатия и без заголовка приложения — так его разбирает
свой декодер в arch.mm) от оригинального data.win к нашему game.ios. Если в папке Steam стоит русификатор,
оригинал лежит рядом как data.orig.win — берём его. Рядом пишется patches.json: какой файл чем патчить,
sha256 исходника (телефон проверяет data.win, затем data.orig.win) и результата.
"""
import hashlib
import json
import os
import subprocess
import sys

steam, games, out_dir, version, xdelta = sys.argv[1:6]
# исходники, из которых собрана сама iDelta: такие data.win «версии игры» не отправляют на сервер — уже есть
build_src = sys.argv[6] if len(sys.argv) > 6 else ""
os.makedirs(out_dir, exist_ok=True)

ITEMS = [("menu", "", "games/game.ios", "game.ios")] + [
    (f"chapter{n}", f"chapter{n}_windows", f"c{n}/games/game.ios", f"chapter{n}_ios/game.ios") for n in range(1, 6)]


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for block in iter(lambda: fh.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


index = {"version": version, "items": []}
for name, sub, target_rel, built_rel in ITEMS:
    folder = os.path.join(steam, sub) if sub else steam
    orig = os.path.join(folder, "data.orig.win")
    src = orig if os.path.exists(orig) else os.path.join(folder, "data.win")
    target = os.path.join(games, built_rel)
    patch = os.path.join(out_dir, name + ".xdelta")
    if os.path.exists(patch):
        os.remove(patch)
    # -A: без заголовка приложения, -S none: без вторичного сжатия, -B: окно источника на весь data.win
    subprocess.run([xdelta, "-e", "-f", "-A", "-S", "none", "-B", "536870912", "-s", src, target, patch], check=True)
    # проверка: патч действительно собирает наш файл
    check = patch + ".check"
    subprocess.run([xdelta, "-d", "-f", "-B", "536870912", "-s", src, patch, check], check=True)
    ok = sha256(check) == sha256(target)
    os.remove(check)
    if not ok:
        sys.exit(f"{name}: патч собирает не тот файл")
    built_from = os.path.join(build_src, sub, "data.win") if build_src else ""
    index["items"].append({"name": name, "dir": sub, "target": target_rel, "patch": name + ".xdelta",
                           "patchSize": os.path.getsize(patch), "source": sha256(src), "result": sha256(target),
                           "ported": sha256(built_from) if built_from and os.path.exists(built_from) else ""})
    print(f"{name}: {os.path.getsize(patch) / 1048576:.2f} МБ (исходник {os.path.basename(src)})")

with open(os.path.join(out_dir, "patches.json"), "w", encoding="utf-8") as fh:
    json.dump(index, fh, ensure_ascii=False, indent=1)
print(f"всего: {sum(i['patchSize'] for i in index['items']) / 1048576:.1f} МБ, версия {version}")
