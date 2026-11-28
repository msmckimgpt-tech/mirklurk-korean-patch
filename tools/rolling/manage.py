"""7일 롤링 관리: start, add-url, status, collect, paste, resume, stop."""
import argparse
import getpass
import os
import re
import sys
from pathlib import Path
from xml.sax.saxutils import escape

import collect
import common as c
import paste

HERE = Path(__file__).resolve().parent


def task_xml(state, store, start):
    """현재 사용자, 로그온 중에만, 최소 권한. pythonw 라서 콘솔 창이 뜨지 않는다."""
    pythonw = Path(sys.executable).with_name("pythonw.exe")
    if not pythonw.exists():
        raise SystemExit(f"pythonw.exe 가 없다: {pythonw}")
    domain = os.environ.get("USERDOMAIN", "")
    user = f"{domain}\\{getpass.getuser()}" if domain else getpass.getuser()
    # -E -s: 환경 변수와 사용자 site-packages 로 끼워 넣은 코드를 읽지 않는다. -I 는 같은 폴더의 import 까지 막는다.
    arguments = f'-E -s -X utf8 "{HERE / "collect.py"}" --data-dir "{store.dir}"'
    stamp = "%Y-%m-%dT%H:%M:%S"
    # 만료 때는 collect.py 가 스스로 지운다. PC 가 꺼져 있었어도 켠 뒤에 지울 수 있게 끝 시각은 넉넉히 둔다.
    end = c.parse_time(state["expires_at"]).astimezone() + c.dt.timedelta(days=30)
    return f"""<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>Mirklurk 한국어 패치 7일 댓글 롤링 (GitHub Issues 읽기 전용 수집)</Description></RegistrationInfo>
  <Triggers><TimeTrigger>
    <Repetition><Interval>PT10M</Interval><StopAtDurationEnd>false</StopAtDurationEnd></Repetition>
    <StartBoundary>{start.strftime(stamp)}</StartBoundary>
    <EndBoundary>{end.strftime(stamp)}</EndBoundary>
    <Enabled>true</Enabled>
  </TimeTrigger></Triggers>
  <Principals><Principal id="Author"><UserId>{escape(user)}</UserId><LogonType>InteractiveToken</LogonType><RunLevel>LeastPrivilege</RunLevel></Principal></Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <StartWhenAvailable>true</StartWhenAvailable>
    <ExecutionTimeLimit>PT5M</ExecutionTimeLimit>
    <DeleteExpiredTaskAfter>PT0S</DeleteExpiredTaskAfter>
    <Enabled>true</Enabled>
  </Settings>
  <Actions Context="Author"><Exec>
    <Command>{escape(str(pythonw))}</Command>
    <Arguments>{escape(arguments)}</Arguments>
    <WorkingDirectory>{escape(str(HERE))}</WorkingDirectory>
  </Exec></Actions>
</Task>
"""


def install_task(store, state):
    xml_path = store.dir / "task.xml"
    xml_path.write_text(task_xml(state, store, c.now().replace(tzinfo=None)), "utf-16")
    proc = c.run_hidden([c.SCHTASKS, "/create", "/tn", state["task_name"], "/xml", str(xml_path)])
    if proc.returncode != 0 or not c.task_exists(state["task_name"]):
        raise SystemExit("예약 작업 생성 실패: " + proc.stderr.decode("cp949", "replace").strip())
    state["task_removed"] = False


def add_link(store, state, url):
    key, url = c.parse_dc_url(url)
    if key in state["links"]:
        print(f"이미 등록된 게시물: {key}")
        return
    state["links"][key] = {"url": url, "added_at": c.iso(c.now()), "seen": {}}
    if not state.get("dc_block_noted"):
        store.enqueue("dcinside", "collect_blocked", "dcinside", c.DC_BLOCK_REASON)
        state["dc_block_noted"] = True
    print(f"등록: {key} (자동 수집 안 함, paste 로 등록)")


def require_state(store):
    state = store.load()
    if state is None:
        raise SystemExit("시작한 롤링이 없다. 먼저 manage.py start --url <게시물 주소>")
    return state


def cmd_start(store, args):
    for url in args.url:
        c.parse_dc_url(url)  # 하나라도 틀리면 아무것도 만들지 않는다
    if not re.fullmatch(r"[A-Za-z0-9-]+/(?!\.{1,2}$)[A-Za-z0-9._-]+", args.repo):
        raise SystemExit("--repo 는 owner/name 형식이어야 한다")
    with store.lock():
        old = store.load()
        if old and old["status"] == "running":
            raise SystemExit("이미 실행 중이다. 링크 추가는 add-url, 새로 시작하려면 먼저 stop")
        if old:
            raise SystemExit(f"이전 롤링 기록이 있다. 보관하려면 {store.dir} 의 이름을 바꾼 뒤 다시 start")
        if c.task_exists(args.task_name):
            raise SystemExit(f"같은 이름의 예약 작업이 이미 있다: {args.task_name}")
        since = c.parse_time(args.since) if args.since else c.now()
        if since + c.DURATION <= c.now():
            raise SystemExit("--since 기준 7일이 이미 지났다")
        if since > c.now() + c.dt.timedelta(minutes=5):
            raise SystemExit("--since 는 링크를 이미 전달받은 시각이어야 한다(미래면 기간이 7일을 넘는다)")
        state = {
            "status": "running", "started_at": c.iso(since), "expires_at": c.iso(since + c.DURATION),
            "repo": args.repo, "gh_path": c.find_gh(), "task_name": None,
            "links": {}, "sources": {},
        }
        if not state["gh_path"]:
            raise SystemExit("gh CLI 를 찾을 수 없다")
        for url in args.url:
            add_link(store, state, url)
        if not args.no_task:
            state["task_name"] = args.task_name
        # 상태를 먼저 저장한다. 작업만 생기고 상태가 없으면 만료 때 지울 주체가 없다.
        store.save(state)
        if state["task_name"]:
            try:
                install_task(store, state)
            except BaseException:
                if c.task_delete(state["task_name"]):
                    store.state_path.unlink()
                raise
            store.save(state)
        store.log(f"시작, 만료 {state['expires_at']}")
    print(f"첫 수집: {collect.run_once(store, force=True)}")
    cmd_status(store, args)


def cmd_add_url(store, args):
    with store.lock():
        state = require_state(store)
        collect.expire_if_due(store, state)
        if state["status"] != "running":
            store.save(state)
            raise SystemExit(f"롤링이 {state['status']} 상태다")
        for url in args.url:
            add_link(store, state, url)
        store.save(state)
    print(f"만료는 그대로: {state['expires_at']}")


def cmd_status(store, args):
    with store.lock():
        state = require_state(store)
        collect.expire_if_due(store, state)
        store.save(state)
    print(f"상태: {state['status']}  시작: {state['started_at']}  만료: {state['expires_at']}")
    name = state.get("task_name")
    print(f"예약 작업: {name or '(만들지 않음)'}  존재: {bool(name) and c.task_exists(name)}")
    for src, info in state["sources"].items():
        print(f"{src}: 마지막 성공 {info.get('last_ok')}  연속 실패 {info.get('failures', 0)}  "
              f"차단 {bool(info.get('blocked'))}  다음 시도 {info.get('next_attempt')}")
        if info.get("last_error"):
            print(f"  마지막 오류: {info['last_error']}")
    for i, (key, link) in enumerate(state["links"].items(), 1):
        print(f"링크 {i}: {key}  마지막 붙여넣기 {link.get('last_paste')}  누적 {len(link['seen'])}  {link['url']}")
    print(f"미처리 {len(store.pending())}건 / 전체 {len(store.queue())}건  데이터: {store.dir}")


def pick_link(state, selector):
    keys = list(state["links"])
    if selector is None:
        if len(keys) == 1:
            return keys[0]
    elif selector.isdigit() and 1 <= int(selector) <= len(keys):
        return keys[int(selector) - 1]
    elif selector in keys:
        return selector
    elif selector.startswith("http") and c.parse_dc_url(selector)[0] in keys:
        return c.parse_dc_url(selector)[0]
    raise SystemExit("--link 로 게시물을 골라야 한다 (status 의 번호, key, 또는 주소)")


def read_input(path):
    data = Path(path).read_bytes()
    for encoding in ("utf-8-sig", "utf-16" if data[:2] in (b"\xff\xfe", b"\xfe\xff") else "cp949"):
        try:
            return data.decode(encoding)
        except UnicodeError:
            pass
    raise SystemExit("파일 인코딩을 읽을 수 없다. UTF-8 로 저장한다")


def cmd_paste(store, args):
    if bool(args.file) == args.clipboard:
        raise SystemExit("파일 경로나 --clipboard 중 하나만 준다")
    if args.clipboard:
        proc = c.run_hidden([c.POWERSHELL, "-NoProfile", "-Command",
                             "[Console]::OutputEncoding=[Text.Encoding]::UTF8; Get-Clipboard -Raw"])
        if proc.returncode != 0:
            raise SystemExit("클립보드를 읽지 못했다")
        text = proc.stdout.decode("utf-8-sig", "replace")
        # 클립보드에는 댓글이 아닌 것(비밀번호, 토큰, 개인 글)이 남아 있을 수 있다.
        if not args.raw and not paste.looks_like_comments(text):
            raise SystemExit("클립보드에서 댓글 시각을 찾지 못해 등록하지 않았다. "
                             "댓글을 다시 복사한다. 댓글이 맞으면 --raw 를 붙인다.")
    else:
        text = read_input(args.file)
    with store.lock():
        state = require_state(store)
        added, stats = paste.register(store, state, pick_link(state, args.link), text, raw=args.raw)
        store.save(state)
    if args.delete and args.file:
        if any(row["text"].endswith(c.CUT_MARK) for row in added):
            print("저장 길이를 넘어 잘린 항목이 있어 입력 파일을 남겼다. 나눠서 다시 등록한다.")
        else:
            Path(args.file).unlink()
            print("입력 파일을 삭제했다")
    print(f"새로 등록 {len(added)}건  {stats}")
    if stats["mode"] == "raw" and not args.raw:
        print("주의: 댓글 시각을 찾지 못해 전체를 한 건으로 등록했다(닉네임이 섞였을 수 있음).")


def cmd_collect(store, args):
    print(f"수집 결과: {collect.run_once(store, force=args.force)}, 미처리 {len(store.pending())}건")


def cmd_resume(store, args):
    with store.lock():
        state = require_state(store)
        state["sources"].setdefault(args.source, {}).update(blocked=False, failures=0, next_attempt=None)
        store.save(state)
    print(f"{args.source} 수집 재개. 차단 원인을 확인한 경우에만 쓴다.")


def cmd_stop(store, args):
    with store.lock():
        state = require_state(store)
        if state["status"] == "running":
            state["status"] = "stopped"
            store.log("사용자/세션이 중지")
        collect.expire_if_due(store, state)
        store.save(state)
    name = state.get("task_name")
    if name and c.task_exists(name):
        raise SystemExit(f"예약 작업이 남아 있다: {name}")
    print(f"중지 완료. 예약 작업 없음. 대기열은 {store.dir} 에 남는다 (미처리 {len(store.pending())}건)")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--data-dir", help="기본 .rolling (시험용으로만 바꾼다)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("start")
    p.add_argument("--url", action="append", required=True)
    p.add_argument("--since", help="첫 링크 전달 시각 ISO 8601. 생략하면 지금")
    p.add_argument("--repo", default=c.DEFAULT_REPO)
    p.add_argument("--task-name", default=c.DEFAULT_TASK)
    p.add_argument("--no-task", action="store_true")
    p = sub.add_parser("add-url")
    p.add_argument("url", nargs="*")
    p.add_argument("--url", dest="url_opt", action="append", default=[])
    sub.add_parser("status")
    p = sub.add_parser("collect")
    p.add_argument("--force", action="store_true")
    p = sub.add_parser("paste")
    p.add_argument("file", nargs="?")
    p.add_argument("--clipboard", action="store_true")
    p.add_argument("--link", help="링크 번호, key, 또는 주소 (링크가 하나면 생략)")
    p.add_argument("--raw", action="store_true", help="나누지 않고 전체를 한 건으로")
    p.add_argument("--delete", action="store_true", help="등록 후 입력 파일 삭제")
    p = sub.add_parser("resume")
    p.add_argument("source", choices=["github"])
    sub.add_parser("stop")
    args = ap.parse_args(argv)
    if args.cmd == "add-url":
        args.url = args.url + args.url_opt
        if not args.url:
            ap.error("add-url 에 주소가 필요하다")
    store = c.Store(args.data_dir)
    try:
        globals()["cmd_" + args.cmd.replace("-", "_")](store, args)
    except ValueError as e:
        raise SystemExit(str(e))


if __name__ == "__main__":
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8", errors="replace")
    main()
