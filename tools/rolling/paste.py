"""사용자가 브라우저에서 직접 복사한 댓글을 대기열에 등록한다. 디시인사이드에는 접속하지 않는다.

댓글 영역을 복사한 글은 보통 '닉네임 / 본문 / 시각' 순서다(한 줄에 탭으로 붙기도 한다).
시각으로 끝나는 곳을 댓글 하나의 끝으로 보고, 첫 줄(닉네임)은 저장하지 않고 버린다.
시각을 하나도 못 찾으면 조용히 버리지 않고 붙여넣은 글 전체를 한 건으로 등록한다.
"""
import re

import common as c

TIME_RE = re.compile(
    r"(?<![\d.])(?:(?:20)?\d\d[.\-/])?(?:0[1-9]|1[0-2])[.\-/](?:0[1-9]|[12]\d|3[01])"
    r"\s+(?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d)?(?=\s*(?:삭제|답글|수정|[xX×])?\s*$)"
)
NOISE_RE = re.compile(
    r"(?:전체\s*(?:댓글|리플).*|댓글\s*\[?\d[\d,]*\]?개?|등록순|최신순|답글순|새로고침|본문\s*보기|"
    r"댓글\s*닫기|삭제|수정|답글|[xX×]|신고|차단)"
)
IP_RE = re.compile(r"\(\d{1,3}\.\d{1,3}\)")
DELETED_RE = re.compile(r"(?:해당\s*)?(?:댓글|리플)은\s*(?:작성자[^.]*)?삭제\s*(?:되었|된).*")
DCCON_RE = re.compile(r"(?:\s|디시콘|이미지|\[디시콘\]|dccon)*", re.I)


def parse_pasted(text):
    """(댓글 목록 [{time, text}], 통계)를 돌려준다."""
    stats = {"deleted": 0, "no_text": 0, "leftover_lines": 0}
    comments, block = [], []
    for raw in _lines(text):
        parts = [p.strip() for p in raw.split("\t") if p.strip()]
        for part in parts:
            if any(DELETED_RE.fullmatch(x) for x in (part, TIME_RE.sub("", part).strip())):
                stats["deleted"] += 1
                block = []
                continue
            m = TIME_RE.search(part)
            if not m:
                if not (NOISE_RE.fullmatch(part) or IP_RE.fullmatch(part)):
                    block.append(part)
                continue
            before = part[: m.start()].strip()
            if before and not IP_RE.fullmatch(before):
                block.append(before)
            if not block:
                continue  # 삭제 안내 뒤에 남은 시각
            body = c.sanitize("\n".join(block[1:]))  # block[0] 은 닉네임
            block = []
            if DCCON_RE.fullmatch(body):
                stats["no_text"] += 1
            else:
                comments.append({"time": re.sub(r"\s+", " ", m.group(0)), "text": body})
    stats["leftover_lines"] = len(block)
    return comments, stats


def looks_like_comments(text):
    """댓글 시각이나 삭제 안내가 하나라도 있는지."""
    comments, stats = parse_pasted(text)
    return bool(comments or stats["deleted"] or stats["no_text"])


def _lines(text):
    # 탭은 필드 구분자이므로 sanitize(탭을 공백으로 바꿈) 전에 줄과 칸을 나눈다.
    for line in text.lstrip("\ufeff").replace("\r\n", "\n").replace("\r", "\n").split("\n"):
        yield "\t".join(c.sanitize(cell) for cell in line.split("\t"))


def register(store, state, link_key, text, raw=False):
    """새 댓글만 대기열에 넣는다. 같은 글을 통째로 다시 붙여넣어도 중복되지 않는다."""
    link = state["links"][link_key]
    comments, stats = ([], {}) if raw else parse_pasted(text)
    mode = "parsed"
    if raw or not (comments or stats["deleted"] or stats["no_text"]):
        body = c.sanitize(text)
        comments, mode = ([{"time": "", "text": body}] if body else []), "raw"
    seen = link.setdefault("seen", {})
    added = []
    for item in comments:
        key = c.digest(item["time"], " ".join(item["text"].split()))
        if key in seen:
            continue
        seen[key] = c.iso(c.now())
        added.append(store.enqueue(
            "dcinside", "new", f"{link_key}:{key}", item["text"],
            link=link["url"], comment_time=item["time"], unparsed=mode == "raw",
        ))
    link["last_paste"] = c.iso(c.now())
    store.log(f"붙여넣기 {link_key} 방식 {mode} 읽음 {len(comments)} 신규 {len(added)} {stats}")
    return added, {"mode": mode, "read": len(comments), **stats}
