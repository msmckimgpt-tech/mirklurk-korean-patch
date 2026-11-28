"""10분마다 예약 작업이 실행하는 수집기. AI 호출 없음.

자동 수집 대상은 GitHub Issues(읽기 전용 GET, gh CLI 로그인)뿐이다.
디시인사이드는 약관상 자동 수집이 금지되어 여기서 접속하지 않는다(paste.py 참고).
만료 시각이 지나면 마지막으로 한 번 수집한 뒤 예약 작업을 스스로 삭제한다.
"""
import argparse
import datetime as dt
import json
import re
import sys

import common as c

BASE_INTERVAL = dt.timedelta(minutes=10)
MAX_BACKOFF = dt.timedelta(hours=6)
FAILING_NOTICE_AT = 3


class Blocked(Exception):
    pass


def decode_pages(raw):
    """gh --paginate 출력(배열이 이어 붙을 수 있음)을 하나의 목록으로 만든다."""
    decoder, pos, rows = json.JSONDecoder(), 0, []
    raw = raw.strip()
    while pos < len(raw):
        value, pos = decoder.raw_decode(raw, pos)
        if not isinstance(value, list):
            raise ValueError("예상과 다른 응답 형식")
        rows.extend(value)
        while pos < len(raw) and raw[pos].isspace():
            pos += 1
    return rows


def gh_get(gh, path):
    proc = c.run_hidden([gh, "api", "--method", "GET", "--paginate", path], timeout=90)
    if proc.returncode != 0:
        err = proc.stderr.decode("utf-8", "replace")
        if re.search(r"HTTP (401|403|429)|rate limit|abuse detection", err, re.I):
            raise Blocked(c.sanitize(err, 300))
        raise RuntimeError(c.sanitize(err, 300) or f"gh 종료 코드 {proc.returncode}")
    return decode_pages(proc.stdout.decode("utf-8"))


def github_records(issues, comments, owner):
    """API 응답을 {ref: 기록}으로 바꾼다. 작성자 이름은 담지 않는다. 저장소 주인의 댓글과 PR 은 뺀다."""
    records, pulls = {}, set()
    for item in issues:
        if "pull_request" in item:
            pulls.add(item["number"])
        elif item.get("author_association") != "OWNER":
            records[f"issue:{item['number']}"] = {
                "text": f"[제목] {item.get('title') or ''}\n{item.get('body') or ''}",
                "link": item.get("html_url"),
            }
    for item in comments:
        m = re.search(r"/issues/(\d+)$", item.get("issue_url") or "")
        number = int(m.group(1)) if m else None
        if number in pulls or item.get("author_association") == "OWNER":
            continue
        records[f"comment:{item['id']}"] = {"text": item.get("body") or "", "link": item.get("html_url")}
    return records


def apply_records(store, state, records):
    """이전에 본 것과 비교해 새 글, 수정, 삭제만 대기열에 넣는다."""
    seen = state.setdefault("seen_github", {})
    counts = {"new": 0, "edited": 0, "deleted": 0}

    def add(kind, ref, text, link):
        store.enqueue("github", kind, ref, text, link=link)
        counts[kind] += 1

    for ref, rec in records.items():
        h = c.digest(rec["text"])
        old = seen.get(ref)
        if old is None or old.get("deleted"):
            add("new", ref, rec["text"], rec["link"])
        elif old["hash"] != h:
            add("edited", ref, rec["text"], rec["link"])
        seen[ref] = {"hash": h, "link": rec["link"], "deleted": False}
    for ref, old in seen.items():
        if ref not in records and not old.get("deleted"):
            old["deleted"] = True
            add("deleted", ref, "", old.get("link"))
    return counts


def collect_github(store, state, force=False, fetch=gh_get):
    src = state["sources"].setdefault("github", {"failures": 0})
    if src.get("blocked"):
        return "blocked"
    t = c.now()
    if not force and src.get("next_attempt") and t < c.parse_time(src["next_attempt"]):
        return "backoff"
    repo = state["repo"]
    try:
        gh = state.get("gh_path") or c.find_gh()
        if not gh:
            raise RuntimeError("gh 를 찾을 수 없다")
        owner = repo.split("/")[0]
        # 댓글을 먼저 읽는다. 뒤에 읽은 목록에는 댓글이 달린 PR 이 모두 들어 있어 PR 댓글이 새지 않는다.
        comments = fetch(gh, f"repos/{repo}/issues/comments?per_page=100")
        issues = fetch(gh, f"repos/{repo}/issues?state=all&per_page=100")
        counts = apply_records(store, state, github_records(issues, comments, owner))
    except Blocked as e:
        src.update(blocked=True, last_error=str(e), failures=src.get("failures", 0) + 1)
        store.enqueue(
            "github", "collect_blocked", repo,
            "GitHub 가 401/403/429 로 응답해 수집을 멈췄다. 원인 확인 후 manage.py resume github.",
        )
        store.log(f"github 차단 신호, 수집 중지: {e}")
        return "blocked"
    except Exception as e:  # 네트워크, 시간 초과, 응답 형식
        n = src.get("failures", 0) + 1
        delay = min(BASE_INTERVAL * 2 ** min(n - 1, 10), MAX_BACKOFF)
        # 예약 실행 시각이 몇 초 흔들려도 한 주기를 더 건너뛰지 않게 1분 당긴다.
        src.update(failures=n, last_error=c.sanitize(f"{type(e).__name__}: {e}", 300),
                   next_attempt=c.iso(t + delay - dt.timedelta(minutes=1)))
        if n == FAILING_NOTICE_AT:
            store.enqueue("github", "collect_failing", repo,
                          f"GitHub 수집이 {n}회 연속 실패했다. log\\collect.log 확인.")
        store.log(f"github 실패 {n}회 연속: {src['last_error']}")
        return "failed"
    src.update(failures=0, next_attempt=None, last_error=None, last_ok=c.iso(t))
    store.log(f"github 성공 신규 {counts['new']} 수정 {counts['edited']} 삭제 {counts['deleted']}")
    return "ok"


def expire_if_due(store, state, at=None, last_result=None):
    """만료됐으면 상태를 바꾸고 예약 작업을 지운다. 지우지 못하면 다음 실행에서 다시 시도한다."""
    at = at or c.now()
    if state["status"] == "running" and at >= c.parse_time(state["expires_at"]):
        state["status"] = "expired"
        message = "7일 롤링 기간이 끝났다. 남은 대기열을 처리하고 최종 보고한다."
        if last_result not in (None, "ok"):
            message += f" 마지막 GitHub 수집은 성공하지 못했다({last_result}). manage.py status 로 확인한다."
        store.enqueue("rolling", "rolling_ended", "expired", message)
        store.log("만료: 수집 종료")
    if state["status"] != "running" and state.get("task_name") and not state.get("task_removed"):
        state["task_removed"] = c.task_delete(state["task_name"])
        store.log(f"예약 작업 삭제 {'완료' if state['task_removed'] else '실패'}: {state['task_name']}")


def run_once(store, force=False):
    with store.lock():
        state = store.load()
        if state is None:
            store.log("상태 파일이 없어 아무것도 하지 않는다")
            return "no_state"
        result = state["status"]
        final = None
        try:
            if state["status"] == "running":
                due = c.now() >= c.parse_time(state["expires_at"])
                result = collect_github(store, state, force=force or due)  # 만료 시 마지막 수집
                final = result if due else None
            expire_if_due(store, state, last_result=final)
        finally:
            store.save(state)
        return result


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--data-dir")
    ap.add_argument("--force", action="store_true", help="백오프를 무시하고 지금 수집")
    args = ap.parse_args(argv)
    store = c.Store(args.data_dir)
    try:
        result = run_once(store, args.force)
    except Exception as e:  # pythonw 에는 콘솔이 없으므로 반드시 로그에 남긴다
        store.log(f"수집기 오류: {type(e).__name__}: {e}")
        return 1
    if sys.stdout:
        print(f"수집 결과: {result}, 미처리 {len(store.pending())}건")
    return 0


if __name__ == "__main__":
    sys.exit(main())
