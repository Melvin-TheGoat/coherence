#!/usr/bin/env python3
"""
Publish one generated deck to Instagram as a carousel.

**This posts publicly. It never runs on a schedule and it never runs without
`--yes`.** The daily launchd job only generates; publishing stays a deliberate
act until you say otherwise.

What Meta actually requires, checked against their docs rather than recalled:

- An Instagram **Professional** account (Business or Creator).
- A Meta app, with the account holding a role on it (admin/developer/tester).
  That puts you on **Standard Access, which is automatically approved**, so
  **no App Review is needed to post to your own account.** App Review is for
  Advanced Access, meaning posting on behalf of strangers, which we never do.
- Permissions `instagram_business_basic` + `instagram_business_content_publish`
  on the Instagram Login path, which needs **no Facebook Page**.
- Every image must be **JPEG at a public URL**. Meta fetches it server side, so
  a local file cannot be used. Our slides render as PNG, so this converts.
- A carousel is built in three steps: a container per image with
  `is_carousel_item=true`, then a CAROUSEL container listing the children and
  carrying the caption, then `media_publish`.

Usage:
    ./publish.py out/2026-11-04-some-deck --dry-run     # validate, upload nothing
    ./publish.py out/2026-11-04-some-deck --yes         # actually post
    ./publish.py --refresh-token                        # extend the 60 day token
"""

from __future__ import annotations

import argparse
import json
import logging
import os
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = Path(os.environ.get("CAROUSEL_REPO", Path.home() / "Documents" / "carousel-generator-v2"))
sys.path.insert(0, str(REPO))

import requests                                   # noqa: E402
from PIL import Image                             # noqa: E402

log = logging.getLogger("publish")
logging.getLogger("carousel").setLevel(logging.WARNING)

GRAPH = "https://graph.instagram.com/v23.0"
# Meta's docs currently say 20, but 10 has been the stable Instagram carousel
# limit for years and the app itself still caps at 10. Staying at 10 costs
# nothing and cannot be the reason a post fails.
MAX_SLIDES = 10


class PublishError(RuntimeError):
    pass


# --- public hosting ---------------------------------------------------------
# Meta curls the image, so it has to be reachable. Melvin's generator already
# has an S3/R2 client with presigned URLs, so this reuses it rather than
# standing up a second one. A 1 hour presign is plenty: Meta fetches the file
# the moment the container is created.

def upload_public(local_jpg: Path, key: str) -> str:
    from generator import storage
    if not storage.is_s3_enabled():
        raise PublishError(
            "No public image host configured. Instagram fetches each slide by "
            "URL, so set S3_BUCKET, AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY "
            "and AWS_ENDPOINT_URL (Cloudflare R2 works) in .env."
        )
    url = storage.upload_file(str(local_jpg), key)
    if not url.startswith("http"):
        raise PublishError(f"storage returned a non-public URL: {url}")
    return url


def as_jpeg(png: Path, out_dir: Path) -> Path:
    """Instagram rejects PNG. Convert, flattening any alpha onto white."""
    dest = out_dir / (png.stem + ".jpg")
    with Image.open(png) as im:
        if im.mode in ("RGBA", "LA", "P"):
            im = im.convert("RGBA")
            flat = Image.new("RGB", im.size, (255, 255, 255))
            flat.paste(im, mask=im.split()[-1])
            im = flat
        else:
            im = im.convert("RGB")
        im.save(dest, "JPEG", quality=92, optimize=True, subsampling=0)
    return dest


# --- graph calls ------------------------------------------------------------

def _post(path: str, token: str, **params) -> dict:
    params["access_token"] = token
    r = requests.post(f"{GRAPH}/{path}", data=params, timeout=60)
    body = r.json() if r.content else {}
    if r.status_code >= 400:
        err = (body.get("error") or {}).get("message", r.text[:300])
        raise PublishError(f"{path} failed ({r.status_code}): {err}")
    return body


def _get(path: str, token: str, **params) -> dict:
    params["access_token"] = token
    r = requests.get(f"{GRAPH}/{path}", params=params, timeout=60)
    body = r.json() if r.content else {}
    if r.status_code >= 400:
        err = (body.get("error") or {}).get("message", r.text[:300])
        raise PublishError(f"{path} failed ({r.status_code}): {err}")
    return body


def wait_ready(container_id: str, token: str, label: str, timeout: int = 180) -> None:
    """A container is not publishable until Meta has fetched and processed it."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        status = _get(container_id, token, fields="status_code,status").get("status_code")
        if status == "FINISHED":
            return
        if status in ("ERROR", "EXPIRED"):
            detail = _get(container_id, token, fields="status").get("status", "")
            raise PublishError(f"{label} came back {status}: {detail}")
        time.sleep(3)
    raise PublishError(f"{label} still not ready after {timeout}s")


def publish_deck(folder: Path, token: str, ig_user: str, dry: bool) -> dict:
    slides = sorted(folder.glob("slide-*.png"))
    if not slides:
        raise PublishError(f"no slide-*.png in {folder}")
    if len(slides) < 2:
        raise PublishError("an Instagram carousel needs at least 2 images")
    if len(slides) > MAX_SLIDES:
        raise PublishError(f"{len(slides)} slides, Instagram allows {MAX_SLIDES}")

    caption = ""
    cap_file = folder / "caption.txt"
    if cap_file.exists():
        caption = cap_file.read_text().strip()
    if len(caption) > 2200:
        log.warning("caption is %d chars, Instagram cuts at 2200", len(caption))
        caption = caption[:2200]

    log.info("%d slides, caption %d chars", len(slides), len(caption))

    if dry:
        log.info("dry run: would convert to JPEG, upload, then post as a carousel")
        for s in slides:
            log.info("  %s", s.name)
        return {"dry_run": True, "slides": [s.name for s in slides]}

    jpg_dir = folder / ".jpg"
    jpg_dir.mkdir(exist_ok=True)

    children = []
    for i, png in enumerate(slides, 1):
        jpg = as_jpeg(png, jpg_dir)
        url = upload_public(jpg, f"otto/{folder.name}/{jpg.name}")
        res = _post(f"{ig_user}/media", token, image_url=url, is_carousel_item="true")
        cid = res["id"]
        wait_ready(cid, token, f"slide {i}")
        children.append(cid)
        log.info("  slide %d ready (%s)", i, cid)

    parent = _post(f"{ig_user}/media", token,
                   media_type="CAROUSEL",
                   children=",".join(children),
                   caption=caption)["id"]
    wait_ready(parent, token, "carousel")

    published = _post(f"{ig_user}/media_publish", token, creation_id=parent)
    log.info("PUBLISHED %s", published.get("id"))
    return {
        "published_at": datetime.now(timezone.utc).isoformat(),
        "media_id": published.get("id"),
        "slides": len(slides),
    }


def whoami(token: str) -> None:
    """Ask Instagram who this token belongs to.

    The dashboard shows the token but not the numeric id, and the id is what
    every publishing call needs. IG_USER_ID is NOT the @handle.
    """
    r = requests.get(f"{GRAPH}/me",
                     params={"fields": "user_id,username,account_type",
                             "access_token": token}, timeout=30)
    body = r.json()
    if r.status_code >= 400:
        raise PublishError(f"{(body.get('error') or {}).get('message', body)}")
    uid = body.get("user_id") or body.get("id")
    print(f"\n  username      @{body.get('username')}")
    print(f"  account type  {body.get('account_type', 'unknown')}")
    print(f"  IG_USER_ID    {uid}\n")
    if str(body.get("account_type", "")).upper() not in ("BUSINESS", "MEDIA_CREATOR", ""):
        print("  WARNING: publishing needs a Professional account "
              "(Business or Creator).\n")
    print(f"Put this line in .env:\n\n  IG_USER_ID={uid}\n")


def refresh_token(token: str, save: bool = False, quiet: bool = False) -> None:
    """Long-lived tokens last 60 days, and refreshing buys another 60.

    No login, no dashboard, no App Review. So whoever generates the first token
    is a one-time dependency: as long as this runs more often than every 60
    days, the token never expires and nobody has to log in again.
    """
    r = requests.get("https://graph.instagram.com/refresh_access_token",
                     params={"grant_type": "ig_refresh_token", "access_token": token},
                     timeout=30)
    body = r.json()
    if r.status_code >= 400:
        raise PublishError(f"refresh failed: {(body.get('error') or {}).get('message', body)}")
    new, days = body["access_token"], int(body.get("expires_in", 0)) // 86400

    if save:
        env = HERE / ".env"
        lines = env.read_text().splitlines() if env.exists() else []
        out, seen = [], False
        for line in lines:
            if line.startswith("IG_ACCESS_TOKEN="):
                out.append(f"IG_ACCESS_TOKEN={new}"); seen = True
            else:
                out.append(line)
        if not seen:
            out.append(f"IG_ACCESS_TOKEN={new}")
        env.write_text("\n".join(out) + "\n")
        (HERE / "state").mkdir(exist_ok=True)
        (HERE / "state" / "token_refreshed.txt").write_text(
            datetime.now(timezone.utc).isoformat())
        if not quiet:
            log.info("token refreshed and saved, good for %d more days", days)
        return

    print("New token (put it in .env as IG_ACCESS_TOKEN):\n")
    print(new)
    print(f"\nValid for {days} more days.")


def refresh_if_stale(days: int = 7) -> None:
    """Called by the daily job. Cheap, silent, and keeps the token immortal."""
    token = os.environ.get("IG_ACCESS_TOKEN", "").strip()
    if not token:
        return
    stamp = HERE / "state" / "token_refreshed.txt"
    if stamp.exists():
        try:
            last = datetime.fromisoformat(stamp.read_text().strip())
            if (datetime.now(timezone.utc) - last).days < days:
                return
        except Exception:
            pass
    try:
        refresh_token(token, save=True, quiet=True)
    except Exception as exc:
        log.warning("token refresh failed: %s", exc)


def main() -> int:
    ap = argparse.ArgumentParser(description="Post one deck to Instagram.")
    ap.add_argument("folder", nargs="?", help="a folder under out/")
    ap.add_argument("--yes", action="store_true", help="required to actually post")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--refresh-token", action="store_true")
    ap.add_argument("--save", action="store_true",
                    help="with --refresh-token, write the new token back to .env")
    ap.add_argument("--refresh-if-stale", action="store_true",
                    help="refresh only if it has been a week (for the daily job)")
    ap.add_argument("--whoami", action="store_true",
                    help="print the numeric IG_USER_ID this token belongs to")
    args = ap.parse_args()

    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)-7s %(message)s",
                        handlers=[logging.StreamHandler(sys.stdout),
                                  logging.FileHandler(HERE / "logs" / "publish.log")])

    import run as runner
    runner.load_env(HERE / ".env")

    token = os.environ.get("IG_ACCESS_TOKEN", "").strip()
    ig_user = os.environ.get("IG_USER_ID", "").strip()

    if args.whoami:
        if not token:
            log.error("Put IG_ACCESS_TOKEN in .env first.")
            return 2
        try:
            whoami(token)
        except PublishError as exc:
            log.error("%s", exc)
            return 1
        return 0

    if args.refresh_if_stale:
        refresh_if_stale()
        return 0

    if args.refresh_token:
        if not token:
            log.error("IG_ACCESS_TOKEN is not set")
            return 2
        refresh_token(token, save=args.save)
        return 0

    if not args.folder:
        ap.error("give me a folder under out/, or --whoami / --refresh-token")
    folder = Path(args.folder)
    if not folder.is_absolute():
        folder = HERE / folder
    if not folder.is_dir():
        log.error("no such folder: %s", folder)
        return 2

    done = folder / "published.json"
    if done.exists() and not args.dry_run:
        log.error("already published on %s. Delete published.json to force.",
                  json.loads(done.read_text()).get("published_at"))
        return 1

    if not args.dry_run:
        if not args.yes:
            log.error("this posts publicly to Instagram. Re-run with --yes.")
            return 1
        if not token or not ig_user:
            log.error("IG_ACCESS_TOKEN and IG_USER_ID are not set. See README.")
            return 2

    try:
        result = publish_deck(folder, token, ig_user, args.dry_run)
    except PublishError as exc:
        log.error("%s", exc)
        return 1
    except Exception:
        log.exception("publish failed")
        return 4

    if not args.dry_run:
        done.write_text(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
