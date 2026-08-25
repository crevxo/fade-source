#!/usr/bin/env python3
"""One-time migration: copy tasks out of TaskTab and into Fade.

TaskTab stores its list as an NSKeyedArchiver blob inside its sandboxed
preferences file. We walk that object graph by hand and write Fade's plain
JSON file. TaskTab itself is never modified -- this only reads.
"""
import plistlib, json, uuid, shutil, os
from datetime import datetime, timezone, timedelta
from pathlib import Path

HOME = Path.home()
SRC = HOME / "Library/Containers/com.fiplab.tasktabmac/Data/Library/Preferences/com.fiplab.tasktabmac.plist"
DEST_DIR = HOME / "Library/Application Support/Fade"
DEST = DEST_DIR / "tasks.json"
BACKUP_DIR = HOME / "Fade/backups"

APPLE_EPOCH = datetime(2001, 1, 1, tzinfo=timezone.utc)


def apple_time(seconds):
    return APPLE_EPOCH + timedelta(seconds=seconds)


def iso(dt):
    return dt.strftime("%Y-%m-%dT%H:%M:%SZ")


def main():
    if not SRC.exists():
        print("No TaskTab preferences found — nothing to import.")
        return

    BACKUP_DIR.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    shutil.copy2(SRC, BACKUP_DIR / f"tasktab-{stamp}.plist")

    prefs = plistlib.load(open(SRC, "rb"))
    blob = prefs.get("items")
    if not blob:
        print("TaskTab has no saved tasks.")
        return

    archive = plistlib.loads(blob)
    objects = archive["$objects"]
    now = datetime.now(timezone.utc)

    def deref(ref):
        return objects[ref.data] if isinstance(ref, plistlib.UID) else ref

    root = deref(archive["$top"]["root"])
    tasks = []
    for ref in root["NS.objects"]:
        item = deref(ref)
        title = deref(item["title"])
        if not isinstance(title, str) or not title.strip():
            continue
        created = apple_time(deref(item["dateCreated"])["NS.time"])
        done = bool(item.get("isComplete"))
        tasks.append({
            "id": str(uuid.uuid4()).upper(),
            "title": title,
            "isComplete": done,
            "dateCreated": iso(created),
            # TaskTab never recorded *when* something was checked off, and its
            # last-edited times are old enough that a 24h rule would delete
            # these on first launch. Start their clock at import instead.
            "dateCompleted": iso(now) if done else None,
        })

    DEST_DIR.mkdir(parents=True, exist_ok=True)
    if DEST.exists():
        shutil.copy2(DEST, BACKUP_DIR / f"fade-{stamp}.json")
    DEST.write_text(json.dumps(tasks, indent=2))

    done_count = sum(1 for t in tasks if t["isComplete"])
    print(f"Imported {len(tasks)} tasks ({done_count} already completed) -> {DEST}")
    print(f"Backup of TaskTab's original data: {BACKUP_DIR}/tasktab-{stamp}.plist")


if __name__ == "__main__":
    main()
