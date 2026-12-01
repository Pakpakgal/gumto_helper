#!/usr/bin/env python3
"""대한성서공회 개역개정(GAE) 본문 페이지를 장 단위로 수집해 raw/ 에 캐시한다.

- 장마다 1회 요청, 요청 간 DELAY 초 대기 (서버 부담 최소화)
- 이미 받은 장(raw/{book}_{chap}.html, 유효성 통과)은 건너뜀 → 재실행 안전
- 사용: python3 crawl.py
"""
import os
import re
import subprocess
import sys
import time

from books import BOOKS

BASE = "https://www.bskorea.or.kr/bible/korbibReadpage.php?version=GAE&book={code}&chap={chap}&sec=1"
DELAY = 1.5
HERE = os.path.dirname(os.path.abspath(__file__))
RAW = os.path.join(HERE, "raw")


def valid(html: str, chap: int) -> bool:
    if "<b>개역개정</b>" not in html or not re.search(r'class="number">1[&-]', html):
        return False
    m = re.search(r'<font class="chapNum">제 (\d+) [장편]</font>', html)
    return (m is None and chap == 1) or (m is not None and int(m.group(1)) == chap)


def fetch(url: str) -> str:
    out = subprocess.run(
        ["curl", "-s", "--max-time", "30", "-A", "Mozilla/5.0 (Macintosh) bible-check", url],
        capture_output=True,
    ).stdout
    return out.decode("utf-8", "replace")


def main() -> int:
    os.makedirs(RAW, exist_ok=True)
    todo = [(code, chap) for code, _abbr, chapters in BOOKS for chap in range(1, chapters + 1)]
    failed = []
    for i, (code, chap) in enumerate(todo, 1):
        path = os.path.join(RAW, f"{code}_{chap:03d}.html")
        if os.path.exists(path) and valid(open(path, encoding="utf-8").read(), chap):
            continue
        ok = False
        for attempt in range(3):
            html = fetch(BASE.format(code=code, chap=chap))
            if valid(html, chap):
                with open(path, "w", encoding="utf-8") as f:
                    f.write(html)
                ok = True
                break
            time.sleep(DELAY * (attempt + 2))
        if not ok:
            failed.append(f"{code} {chap}")
        print(f"[{i}/{len(todo)}] {code} {chap} {'ok' if ok else 'FAIL'}", flush=True)
        time.sleep(DELAY)
    print(f"done. failed={len(failed)} {failed}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
