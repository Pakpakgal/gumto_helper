#!/usr/bin/env python3
"""raw/ 의 대한성서공회 개역개정 HTML → 앱용 bible.json 생성 + 구판 대비 차이 리포트.

사용: python3 build.py [구판 bible.json 경로]
산출: out/bible.json, out/report.md, out/diff.json
"""
import html
import json
import os
import re
import sys

from books import BOOKS

HERE = os.path.dirname(os.path.abspath(__file__))
RAW = os.path.join(HERE, "raw")
OUT = os.path.join(HERE, "out")
OLD = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "../../MacApp/Resources/bible.json")

NUM_RE = re.compile(r'<span class="number">\s*(\d+)(?:\s*[-~]\s*(\d+))?(?:&nbsp;|\s)*</span>')


FONT_TAG = re.compile(r"<font\b|</font>", re.I)


def strip_small_titles(s: str) -> str:
    """<font class="smallTitle"> … </font> 를 중첩 <font> 짝을 세어 통째로 제거 (절 중간 소제목 포함)."""
    marker = '<font class="smallTitle">'
    while (start := s.find(marker)) != -1:
        depth, pos, end = 0, start, len(s)
        for m in FONT_TAG.finditer(s, start):
            depth += 1 if m.group(0).lower().startswith("<font") else -1
            if depth == 0:
                end = m.end()
                break
        s = s[:start] + " " + s[end:]
    return s


def clean(fragment: str) -> str:
    s = fragment
    s = re.sub(r"<div id='D_[^>]*class=D2.*?</div>", "", s, flags=re.S)       # 각주 팝업
    s = re.sub(r"<a class=comment.*?</a>", "", s, flags=re.S)                 # 각주 번호 1)
    s = strip_small_titles(s)                                                 # 소제목(절 중간 포함)
    s = re.sub(r"<font style='display:none;'.*?</font>", "", s, flags=re.S)  # 숨김 책 이름
    s = re.sub(r"<br\s*/?>", " ", s)
    s = re.sub(r"<[^>]+>", "", s)                                             # 나머지 태그는 공백 없이 제거
    s = html.unescape(s).replace("\xa0", " ")
    return " ".join(s.split())


def parse_chapter(path: str):
    t = open(path, encoding="utf-8").read()
    body = t.split("<b>개역개정</b>", 1)[1]
    body = body.split('<div style="width:100%;text-align: center">', 1)[0]
    body = re.sub(r'<font class="chapNum">.*?</font>', "", body, flags=re.S)
    body = re.sub(r"<font style='display:none;'.*?</font>", "", body, flags=re.S)
    marks = list(NUM_RE.finditer(body))
    heading = clean(body[: marks[0].start()]) if marks else ""
    verses = []
    for i, m in enumerate(marks):
        end = marks[i + 1].start() if i + 1 < len(marks) else len(body)
        verses.append((int(m.group(1)), int(m.group(2)) if m.group(2) else None, clean(body[m.end():end])))
    return heading, verses


def norm(s: str) -> str:
    return re.sub(r"[\s\W_]", "", s)


def main():
    os.makedirs(OUT, exist_ok=True)
    new, ranges, problems, headings = {}, [], [], []
    for code, abbr, chapters in BOOKS:
        for ch in range(1, chapters + 1):
            path = os.path.join(RAW, f"{code}_{ch:03d}.html")
            if not os.path.exists(path):
                problems.append(f"누락된 장: {abbr}{ch}")
                continue
            heading, verses = parse_chapter(path)
            if heading:
                headings.append(f"{abbr}{ch}: {heading}")
            if not verses:
                problems.append(f"절 없음: {abbr}{ch}")
            expect = 1
            for v, v2, text in verses:
                key = f"{abbr}{ch}:{v}"
                if v != expect:
                    problems.append(f"절 번호 불연속: {key} (예상 {expect})")
                expect = (v2 or v) + 1
                if v2:
                    ranges.append(f"{abbr}{ch}:{v}-{v2}")
                if not text:
                    problems.append(f"빈 절: {key}")
                if re.search(r"(또는|히 ,|헬 ,|\d+\))", text) and len(text) < 15:
                    problems.append(f"각주 혼입 의심: {key} → {text}")
                new[key] = text

    old_raw = json.load(open(OLD, encoding="utf-8"))
    old = {k: " ".join(v.split()) for k, v in old_raw.items() if re.match(r"^[가-힣]+\d+:\d+$", k)}
    old_bad = sorted(k for k in old_raw if not re.match(r"^[가-힣]+\d+:\d+$", k))

    changed = [k for k in new if k in old and norm(old[k]) != norm(new[k])]
    spacing = [k for k in new if k in old and old[k] != new[k] and norm(old[k]) == norm(new[k])]
    added = [k for k in new if k not in old]
    removed = [k for k in old if k not in new]

    with open(os.path.join(OUT, "bible.json"), "w", encoding="utf-8") as f:
        json.dump(new, f, ensure_ascii=False, indent=0)
    with open(os.path.join(OUT, "diff.json"), "w", encoding="utf-8") as f:
        json.dump({k: {"old": old[k], "new": new[k]} for k in changed}, f, ensure_ascii=False, indent=1)

    golden = {
        "사55:9": "높음이니라", "사55:11": "형통함이니라", "시119:40": "주의 의로",
        "사40:22": "땅 위 궁창에", "창1:1": "태초에 하나님이 천지를 창조하시니라",
        "요3:16": "영생을 얻게 하려 하심이라",
    }
    gold_res = {k: (w in new.get(k, "")) for k, w in golden.items()}

    L = ["# 개역개정 bible.json 재생성 리포트", "",
         "- 출처: 대한성서공회 성경읽기 (version=GAE)",
         f"- 장: {sum(c for *_, c in BOOKS)} / 절(신판): {len(new)} / 절(구판, 정상 키): {len(old)}", "",
         "## 기준 구절 확인", ""]
    L += [f"- {'✅' if ok else '❌'} {k} — '{golden[k]}'" for k, ok in gold_res.items()]
    L += ["", "## 요약", "",
          f"- 본문이 바뀐 절: **{len(changed)}**",
          f"- 띄어쓰기·공백만 다른 절: {len(spacing)}",
          f"- 신판에만 있는 절: {len(added)}",
          f"- 구판에만 있는 절: {len(removed)}",
          f"- 합쳐진 절(범위 번호): {len(ranges)} {ranges}",
          f"- 구판의 비정상 키(앱이 무시하던 것): {old_bad}",
          f"- 파싱 경고: {len(problems)}", ""]
    if problems:
        L += ["## 파싱 경고", ""] + [f"- {p}" for p in problems] + [""]
    if added or removed:
        L += ["## 절 구성 차이", ""] + [f"- 신판에만: {k} — {new[k]}" for k in added] + \
             [f"- 구판에만: {k} — {old[k]}" for k in removed] + [""]
    L += ["## 본문이 바뀐 절 (구판 → 신판)", "", "| 절 | 구판 | 신판 |", "|---|---|---|"]
    L += [f"| {k} | {old[k]} | {new[k]} |" for k in changed]
    L += ["", f"## 장 머리 텍스트 (시편 표제 등, 절 밖에 있어 제외됨): {len(headings)}건", ""]
    L += [f"- {h}" for h in headings[:200]]
    with open(os.path.join(OUT, "report.md"), "w", encoding="utf-8") as f:
        f.write("\n".join(L) + "\n")

    print(f"new={len(new)} old={len(old)} changed={len(changed)} spacing={len(spacing)} "
          f"added={len(added)} removed={len(removed)} ranges={len(ranges)} problems={len(problems)} "
          f"headings={len(headings)} golden={gold_res}")


if __name__ == "__main__":
    main()
