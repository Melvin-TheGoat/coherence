#!/usr/bin/env python3
"""Which carousels still need to go to Google Drive.

The evening scheduled task (Claude app, "Otto carousels to Drive") reads this
to know what to upload, then marks each deck done. Uploading itself happens
through the Google Drive connector, which only that task can reach, so this
script never talks to Google: it only keeps the list.

  ./drive_queue.py list            pending decks as JSON: folder, files, sha256
  ./drive_queue.py done <deck>     mark one deck uploaded (with its Drive id)
  ./drive_queue.py status          how many are pending and uploaded

State lives in state/drive.json. Refused decks (out/rejected) never go.
"""
import hashlib
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
OUT = ROOT / "out"
STATE = ROOT / "state" / "drive.json"
# What goes up from each deck. deck.json and meta.json are pipeline internals.
SHIP = ("slide-", "caption.txt")


def load():
    if STATE.exists():
        return json.loads(STATE.read_text())
    return {"folder_id": None, "uploaded": {}}


def save(s):
    STATE.parent.mkdir(exist_ok=True)
    STATE.write_text(json.dumps(s, indent=2) + "\n")


def decks():
    return sorted(
        d for d in OUT.iterdir()
        if d.is_dir() and d.name != "rejected" and any(d.glob("slide-*.png"))
    )


def sha(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()


def main(argv):
    s = load()
    cmd = argv[1] if len(argv) > 1 else "status"
    if cmd == "list":
        pending = []
        for d in decks():
            if d.name in s["uploaded"]:
                continue
            files = [
                {"name": f.name, "path": str(f), "sha256": sha(f),
                 "mime": "image/png" if f.suffix == ".png" else "text/plain"}
                for f in sorted(d.iterdir()) if f.name.startswith(SHIP)
            ]
            pending.append({"deck": d.name, "files": files})
        print(json.dumps({"folder_id": s["folder_id"], "pending": pending}, indent=2))
    elif cmd == "done":
        if len(argv) < 3:
            sys.exit("usage: drive_queue.py done <deck> [drive-folder-id]")
        deck = argv[2]
        if not (OUT / deck).is_dir():
            sys.exit(f"no such deck: {deck}")
        s["uploaded"][deck] = argv[3] if len(argv) > 3 else True
        save(s)
        print(f"marked {deck}")
    elif cmd == "set-folder":
        s["folder_id"] = argv[2]
        save(s)
        print(f"Drive folder set to {argv[2]}")
    elif cmd == "status":
        n = len(decks())
        up = sum(1 for d in decks() if d.name in s["uploaded"])
        print(f"{up} of {n} decks in Drive, {n - up} pending. Folder: {s['folder_id']}")
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv)
