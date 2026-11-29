"""Загрузка готового game.ios на сервер iDelta (R2 multipart по 80 МБ: бесплатный Cloudflare режет запросы на 100 МБ).

    python upload_result.py <файл> <имя: menu | chapterN>      (JOB, SERVER, SECRET — из окружения)
"""
import json
import os
import sys
import time
import urllib.parse
import urllib.request

path, name = sys.argv[1:3]
server, secret, job = os.environ["SERVER"], os.environ["SECRET"], os.environ["JOB"]
PART = 80 * 1024 * 1024


def call(action, data=None, **q):
    q.update(secret=secret, job=job, name=name)
    url = f"{server}/convert/result/{action}?" + urllib.parse.urlencode(q)
    for attempt in range(5):
        try:
            req = urllib.request.Request(url, data=data, method="POST", headers={"User-Agent": "iDelta-convert"})
            with urllib.request.urlopen(req, timeout=600) as r:
                return json.loads(r.read())
        except Exception as e:
            print(f"{action}: попытка {attempt + 1}: {e}")
            time.sleep(5)
    sys.exit(f"{action}: не удалось")


up = call("start")["uploadId"]
parts = []
with open(path, "rb") as fh:
    n = 1
    while True:
        chunk = fh.read(PART)
        if not chunk:
            break
        parts.append(call("part", data=chunk, uploadId=up, part=n)["part"])
        print(f"{name}: часть {n}")
        n += 1
call("complete", data=json.dumps(parts).encode(), uploadId=up)
print(f"{name}: загружено {os.path.getsize(path)} байт")
