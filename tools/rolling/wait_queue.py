"""Claude 세션이 백그라운드로 실행해 두면, 미처리 항목이 생길 때 요약을 출력하고 끝나 세션을 깨운다.

  wait_queue.py                 미처리 항목이 있으면 바로, 없으면 생길 때까지 기다렸다가 출력
  wait_queue.py list            기다리지 않고 미처리 항목 출력
  wait_queue.py show <id>       한 건을 저장된 길이까지 출력
  wait_queue.py ack <id...> --result fixed|no_change|reply_only|deferred|noted [--note 글]

종료 코드: 0 항목 있음, 2 롤링이 끝났고 남은 항목 없음, 3 --timeout 초과
"""
import argparse
import sys
import time

import collect
import common as c


def describe(item):
    head = f"[{item['id']}] {item['source']} / {item['kind']} / 수집 {item['collected_at']}"
    if item.get("comment_time"):
        head += f" / 댓글 시각 {item['comment_time']}"
    if item.get("unparsed"):
        head += " / 나누지 못한 붙여넣기"
    if item.get("link"):
        head += f"\n게시 위치: {c.sanitize(item['link'], 300)}"
    if not item["text"]:
        return head
    if item["source"] == "rolling" or item["kind"].startswith("collect_"):
        return head + "\n" + item["text"]  # 도구가 만든 안내문
    return head + "\n" + c.wrap_untrusted(item["text"])


def report(items, limit):
    print(f"미처리 {len(items)}건")
    for item in items[:limit]:
        print("\n" + describe(item))
    if len(items) > limit:
        print(f"\n(나머지 {len(items) - limit}건은 처리 후 다시 실행하거나 list --limit 로 본다)")


def check_expiry(store):
    """예약 작업이 돌지 못한 경우에도 세션 쪽에서 만료를 반영한다."""
    with store.lock():
        state = store.load()
        if state:
            before = (state["status"], state.get("task_removed"))
            collect.expire_if_due(store, state)
            if before != (state["status"], state.get("task_removed")):
                store.save(state)
        return state


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--data-dir")
    ap.add_argument("command", nargs="?", default="wait", choices=["wait", "list", "show", "ack"])
    ap.add_argument("ids", nargs="*")
    ap.add_argument("--result", choices=["fixed", "no_change", "reply_only", "deferred", "noted"])
    ap.add_argument("--note", default="")
    ap.add_argument("--limit", type=int, default=20)
    ap.add_argument("--interval", type=float, default=20)
    ap.add_argument("--timeout", type=float, default=0, help="초. 0 이면 무기한")
    args = ap.parse_args(argv)
    store = c.Store(args.data_dir)

    if args.command == "list":
        report(store.pending(), args.limit)
        return 0
    if args.command in ("show", "ack"):
        known = {q["id"]: q for q in store.queue()}
        missing = [i for i in args.ids if i not in known]
        if missing or not args.ids:
            print("없는 id: " + ", ".join(c.sanitize(i, 40) for i in missing) if missing else "id 가 필요하다")
            return 1
        if args.command == "show":
            for i in args.ids:
                item = known[i]
                print(describe({**item, "text": ""}))
                print(c.wrap_untrusted(item["text"], c.STORE_LIMIT))
            return 0
        if not args.result:
            ap.error("ack 에는 --result 가 필요하다")
        with store.lock():
            for i in args.ids:
                store.ack(i, args.result, args.note)
        print(f"처리 표시 {len(args.ids)}건, 남은 미처리 {len(store.pending())}건")
        return 0

    started = time.monotonic()
    while True:
        try:
            state = check_expiry(store)
        except TimeoutError:
            time.sleep(args.interval)  # 수집이 길어지는 중. 대기를 끝내지 않는다
            continue
        items = store.pending()
        if items:
            report(items, args.limit)
            return 0
        if state is None or state["status"] != "running":
            print("롤링이 실행 중이 아니고 남은 항목이 없다")
            return 2
        if args.timeout and time.monotonic() - started >= args.timeout:
            print("시간 초과: 새 항목 없음")
            return 3
        time.sleep(args.interval)


if __name__ == "__main__":
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8", errors="replace")
    sys.exit(main())
