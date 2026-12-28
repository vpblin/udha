#!/usr/bin/python3
"""Udha Meet: gives Udha's "Them" transcript lines the real speaker names from Google Meet captions.

bridge.py receives the captions and, when Udha itself was recording the same call, saves them here.
The worker then finds the Udha meeting that overlaps it in time and rewrites the
speaker field of its system-audio lines in transcript.jsonl. Mic lines stay "Me".
The saved captions are deleted about three hours after the call, so late lines can still be named.
Python 3.9 compatible (macOS system python).
"""
import json, os, re, time, threading, shutil, http.server
from datetime import datetime
from pathlib import Path

HOME = Path.home()
MEETINGS = Path(os.environ.get("UDHA_MEETINGS_DIR", HOME / "Library/Application Support/Udha.AI/Meetings"))
DATA = Path(os.environ.get("UDHA_NAMES_DATA", HOME / "Library/Application Support/Udha-Meet-Names"))
SESSIONS = DATA / "sessions"
LOG = DATA / "merge.log"
CAPTION_LEAD_MS = 1500   # captions show up about a second after the words
CAPTION_TAIL_MS = 500
NEAREST_MS = 3000
SETTLE_S = 60            # transcript.jsonl must be untouched this long before merging
GIVE_UP_S = 3 * 3600
LOCK = threading.RLock()


def log(msg):
    DATA.mkdir(parents=True, exist_ok=True)
    with open(LOG, "a") as f:
        f.write("%s %s\n" % (time.strftime("%Y-%m-%d %H:%M:%S"), msg))


def parse_iso(s):
    s = s.strip().replace("Z", "+00:00")
    m = re.match(r"^(.*?)(\.\d+)?([+-]\d\d:\d\d)$", s)
    if m:
        frac = (m.group(2) or ".0")[:7].ljust(7, "0")
        s = m.group(1) + frac + m.group(3)
    return datetime.fromisoformat(s).timestamp() * 1000


def words(text):
    return set(re.findall(r"[^\W_]+", text.lower()))


def assign_names(segments, utterances):
    """One name (or None) per segment. segments: dicts with epoch-ms start/end and text."""
    caps = []
    for u in utterances:
        name = u["name"].strip()
        if not name or name.lower() == "you":   # your own captions are the mic, already "Me"
            continue
        caps.append((u["start"] - CAPTION_LEAD_MS, u["end"] + CAPTION_TAIL_MS, name, words(u["text"])))
    out = []
    for seg in segments:
        s, e = seg["start"], seg["end"]
        sw = words(seg["text"])
        scores = {}
        for cs, ce, name, cw in caps:
            overlap = max(0.0, min(e, ce) - max(s, cs))
            if overlap <= 0:
                continue
            shared = len(sw & cw) / max(1, len(sw))
            scores[name] = scores.get(name, 0.0) + overlap / 1000.0 + 2 * shared
        if scores:
            out.append(max(scores, key=scores.get))
            continue
        best, gap_best = None, NEAREST_MS
        for cs, ce, name, _ in caps:
            gap = max(cs - e, s - ce)
            if gap < gap_best:
                best, gap_best = name, gap
        out.append(best)
    return out


def is_unnamed(speaker):
    return speaker == "Them" or re.match(r"^Them \d+$", speaker or "") is not None


def merge_meeting(folder, utterances):
    meta = json.loads((folder / "meeting.json").read_text())
    created = parse_iso(meta["createdAt"])
    tfile = folder / "transcript.jsonl"
    rows = []
    for line in tfile.read_text(encoding="utf-8").splitlines():
        if line.strip():
            rows.append(json.loads(line))
    todo = [r for r in rows if r.get("source") == "system" and is_unnamed(r.get("speaker", ""))]
    if not todo:
        return 0, len(rows)
    segs = [{"start": created + r["startTime"] * 1000, "end": created + r["endTime"] * 1000, "text": r["text"]} for r in todo]
    names = assign_names(segs, utterances)
    named = 0
    for r, n in zip(todo, names):
        if n:
            r["speaker"] = n
            named += 1
    if named:
        backup = folder / "transcript.jsonl.pre-names"
        if not backup.exists():
            shutil.copy(tfile, backup)
        tmp = folder / "transcript.jsonl.tmp"
        tmp.write_text("".join(json.dumps(r, ensure_ascii=False, separators=(",", ":")) + "\n" for r in rows), encoding="utf-8")
        os.replace(str(tmp), str(tfile))
        md = ["# " + meta.get("title", "Meeting"), "", "Speaker names come from Meet captions; lines marked ? had no caption nearby.", ""]
        for r in sorted(rows, key=lambda r: r["startTime"]):
            mm, ss = divmod(int(r["startTime"]), 60)
            sp = r["speaker"] if not is_unnamed(r["speaker"]) else "?"
            md.append("[%02d:%02d] **%s**: %s" % (mm, ss, sp, r["text"]))
        (folder / "transcript-named.md").write_text("\n".join(md) + "\n", encoding="utf-8")
    return named, len(rows)


def overlapping_meetings(started, stopped):
    found = []
    if not MEETINGS.is_dir():
        return found
    for mj in MEETINGS.glob("*/meeting.json"):
        try:
            meta = json.loads(mj.read_text())
            c = parse_iso(meta["createdAt"])
            e = parse_iso(meta["endedAt"]) if meta.get("endedAt") else None
        except Exception as ex:
            log("cannot read %s: %s" % (mj, ex))
            continue
        if e is None:
            continue
        ov = min(e, stopped) - max(c, started)
        if ov >= 20000 and (mj.parent / "transcript.jsonl").exists():
            found.append(mj.parent)
    return found


def session_path(sid):
    return SESSIONS / (re.sub(r"[^A-Za-z0-9_.-]", "_", sid)[:120] + ".json")


def save_session(s):
    SESSIONS.mkdir(parents=True, exist_ok=True)
    p = session_path(s["id"])
    tmp = p.with_suffix(".tmp")
    tmp.write_text(json.dumps(s, ensure_ascii=False))
    os.replace(str(tmp), str(p))


def try_merge(s, now_ms):
    """Merge a stopped session; returns True when nothing more is to be done."""
    if not s.get("utterances"):
        log("%s: no captions captured; nothing to name" % s["id"])
        return True
    if now_ms - s["stopped_at"] > GIVE_UP_S * 1000:
        if not s.get("merged"):
            log("%s: gave up (no finished Udha meeting matched)" % s["id"])
        return True
    folders = overlapping_meetings(s["started_at"], s["stopped_at"])
    if not folders:
        return False
    done = s.setdefault("merged", {})
    for f in folders:
        mtime = (f / "transcript.jsonl").stat().st_mtime
        if time.time() - mtime < SETTLE_S:
            continue
        if done.get(f.name) == mtime:
            continue
        named, total = merge_meeting(f, list(s["utterances"].values()))
        done[f.name] = (f / "transcript.jsonl").stat().st_mtime
        log("%s: named %d of %d lines in %s" % (s["id"], named, total, f.name))
    save_session(s)
    # keep watching for late chunks until the give-up window ends
    return False


def worker():
    while True:
        try:
            with LOCK:
                for p in SESSIONS.glob("*.json") if SESSIONS.is_dir() else []:
                    s = json.loads(p.read_text())
                    if s.get("stopped_at"):
                        if try_merge(s, time.time() * 1000):
                            p.unlink()
        except Exception as e:
            log("worker error: %s" % e)
        time.sleep(20)


class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, code, obj):
        b = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)
