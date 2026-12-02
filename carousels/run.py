#!/usr/bin/env python3
"""
Otto's unattended carousel runner.

Melvin's carousel-generator-v2 supplies the ENGINE (its `generator/` package):
the feeds, the script model, the image models, the overlay renderer and the
Otto brand assets. This script is the 808 half of the job:

  1. choose a subject that is actually ours, rather than whatever a health feed
     happened to publish,
  2. hand the model 808's own brief as authoritative voice rules,
  3. render through Melvin's overlay,
  4. REFUSE to publish a deck that breaks a rule in that brief.

It deliberately does not touch his FastAPI app, Supabase, Stripe, Redis or the
arq worker. Those are the SaaS wrapper around `generator/`. A cron job needs
none of them, and skipping them is what lets this run on a Mac with no Docker,
no Homebrew and no admin password.

Output per run:  out/YYYY-MM-DD-slug/slide-01.png ... caption.txt  meta.json
A deck that fails a gate goes to out/rejected/ with the reason, and nothing is
written to the publish folder. Silence is the correct failure mode here: a
missing carousel costs a day, a bad one costs the account.
"""

from __future__ import annotations

import argparse
import asyncio
import json
import logging
import os
import random
import re
import sys
import unicodedata
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = Path(os.environ.get("CAROUSEL_REPO", Path.home() / "Documents" / "carousel-generator-v2"))

if not (REPO / "generator").is_dir():
    sys.exit(f"carousel-generator-v2 not found at {REPO}. Set CAROUSEL_REPO.")
sys.path.insert(0, str(REPO))

from generator import captions as gcaptions          # noqa: E402
from generator import images as gimages              # noqa: E402
from generator import overlay as goverlay            # noqa: E402
from generator import prompts as gprompts            # noqa: E402
from generator import rss_feeds                      # noqa: E402
from generator import scraper                        # noqa: E402
from generator import scripts as gscripts            # noqa: E402

log = logging.getLogger("otto")
# The overlay module announces every font substitution at import. True but noisy.
logging.getLogger("carousel").setLevel(logging.WARNING)


# ----------------------------------------------------------------------------
# The gates. These mirror marketing/CAROUSEL_BRIEF.md section 2 and section 13,
# and tools/carousel.swift's stance: refuse rather than warn. A warning in an
# unattended pipeline is a thing nobody reads.
# ----------------------------------------------------------------------------

# Rule 1 of the brief, and the rule Aziz has raised more times than any other.
DASHES = "—–‒―"

HARD_FAIL = [
    (r"scientifically proven", "the brief bans it outright"),
    (r"\b23 minutes?\b", "the refocus stat has no paper behind it (brief 2.6)"),
    (r"download now", "banned CTA"),
    (r"app ?store", "the brief bans naming the App Store in deck copy"),
    (r"\b48\s?%", "the cardiac figure may not appear in social content (brief 9)"),
    # Claiming to READ these is the lie. Naming a paced tone is not, and
    # "brainwave-paced tones" is a real shipped feature, so the verb is gated
    # rather than the noun. Bare mentions fall through to SOFT_FLAG, which is
    # exactly what the brief says the renderer does ("print a warning").
    (r"\b(read|measur|track|detect|monitor|sens|scan|see)\w*\b[^.]{0,40}"
     r"\b(brainwaves?|theta|hrv|nervous system)\b",
     "808 measures motion and averaged heart rate, nothing else (brief 2.5)"),
    (r"\b(brainwaves?|theta|hrv|nervous system)\b[^.]{0,30}\b(are|is) (read|measured|tracked)\b",
     "808 measures motion and averaged heart rate, nothing else (brief 2.5)"),
    (r"\brewire", "banned word (brief 2)"),
    (r"\bbiohack", "banned word (brief 2)"),
    (r"unlock your potential", "banned phrase (brief 2)"),
    (r"\boptimi[sz]e\b", "banned word (brief 2)"),
    (r"\btransform(s|ed|ing)?\b", "banned word (brief 2)"),
    # Brief 2.4: no health outcome claims. 808 is a wellness app.
    (r"\bcures?\b", "health claim (brief 2.4)"),
    (r"\b(treats?|treating|heals?|healing|prevents?|preventing|diagnos\w*)\b[^.]{0,40}"
     r"\b(anxiet\w*|depress\w*|insomnia|ptsd|adhd|pain|illness\w*|disease\w*|disorder\w*"
     r"|symptoms?|conditions?|burnout)\b", "health claim (brief 2.4)"),
    (r"lowers? (your )?blood pressure", "health claim (brief 2.4)"),
    (r"\bfix(es)? (your )?(anxiety|sleep|depression)\b", "health claim (brief 2.4)"),
    # Brief 2.3: the only number 808 is entitled to is one measured off a wrist.
    (r"waitlist", "808 is live on the App Store. There is no waitlist."),
    (r"\bjoin \d[\d,]*\b", "invented user count (brief 2.3)"),
    (r"\b\d[\d,]*\+? (users|meditators|people) (use|trust|love)", "invented user count (brief 2.3)"),
    (r"\b\d[\d.]*\s?(stars?\b|/\s?5\b)", "we have no ratings to quote (brief 2.3)"),
]

# Judgement calls a machine should not make alone. These do not block the run,
# they are written into meta.json so the weekly review has something to look at.
SOFT_FLAG = [
    (r"\b(brainwaves?|theta|hrv|nervous system)\b",
     "names a signal 808 does not read. Fine as a tone name, wrong as a claim."),
    (r"\bguarantee", "promises an outcome"),
    (r"\bproven\b", "check the claim is about meditation, not about 808"),
    (r"\bstudy|\bresearch|\bscientists?\b", "research slide: needs the 'about meditation, not about 808' caveat (brief 9)"),
    (r"\b\d[\d.,]*\s?%", "a percentage: must be one of the four approved figures (brief 9)"),
]


def slide_text(slide: dict) -> str:
    """Every word the renderer will actually draw on one slide."""
    parts = []
    main = slide.get("main_text") or []
    if isinstance(main, str):
        main = [main]
    parts.extend(str(x) for x in main)
    for key in ("subtitle", "narration", "accent_lines"):
        v = slide.get(key)
        if isinstance(v, list):
            parts.extend(str(x) for x in v)
        elif v:
            parts.append(str(v))
    return "\n".join(parts)


def check_copy(deck: list[dict], caption: str) -> tuple[list[str], list[str]]:
    """Return (failures, flags). A non-empty failures list means do not publish."""
    failures: list[str] = []
    flags: list[str] = []

    pieces = [(f"slide {i}", slide_text(s)) for i, s in enumerate(deck, 1)]
    pieces.append(("caption", caption or ""))

    for where, text in pieces:
        if not text:
            continue
        norm = unicodedata.normalize("NFKC", text)

        for ch in DASHES:
            if ch in norm:
                line = next((l.strip() for l in norm.splitlines() if ch in l), "")
                failures.append(f"{where}: em/en dash in {line!r}. Restructure the sentence.")
                break

        low = norm.lower()
        carries_caveat = any(c in low for c in
                             ("not on 808", "not about 808", "none of it is medical",
                              "not medical advice", "research on meditation, not"))
        for pattern, why in HARD_FAIL:
            m = re.search(pattern, low)
            if m:
                failures.append(f"{where}: {m.group(0)!r} -- {why}")
        for pattern, why in SOFT_FLAG:
            m = re.search(pattern, low)
            if m:
                if carries_caveat and ("caveat" in why or "approved figures" in why):
                    continue
                flags.append(f"{where}: {m.group(0)!r} -- {why}")

    return failures, flags


# ----------------------------------------------------------------------------
# Subject choice. The wellness feeds are broad health news (a G-spot obituary
# and an ADHD piece came back on the first live fetch), so a headline has to
# earn its way into an Otto carousel.
# ----------------------------------------------------------------------------

# A headline only qualifies if it is CORE: actually about the practice or the
# attention it trains. Everything else is a supporting term that can raise a
# qualifying headline's rank but can never let one in on its own.
#
# This is stricter than it first was, and the run on 4 Nov is why. "Scientists
# discover how deep sleep builds muscle, burns fat, and boosts the brain"
# scored through on "sleep" and "brain", and the deck it produced was a
# sleep-science post with growth hormone, the glymphatic system and #gym in it.
# Nothing in it was false, and none of it was 808. An article drives the deck,
# so the article has to be ours before anything downstream can save it.
CORE = [
    "meditat", "mindful", "breathwork", "breathing exercis", "breathing practic",
    "contemplat", "mind wander", "mind-wander", "overthink", "rumina",
    "stillness", "sit quietly", "inner calm", "attention span", "present moment",
]

SUPPORT = [
    "stress", "anxiet", "calm", "focus", "attention", "habit", "burnout",
    "presence", "cortisol", "routine", "consisten", "discipline", "distract",
    "screen time", "phone", "dopamine", "doomscroll", "quiet", "sleep",
]

NEVER = [
    "died", "death", "obituary", "dies", "killed", "funeral",
    "cancer", "tumor", "tumour", "chemo", "diagnos", "surgery", "stroke",
    "sex", "g-spot", "orgasm", "libido", "fertility", "pregnan",
    "drug", "medication", "dose", "pill", "supplement", "vaccine",
    "suicide", "self-harm", "overdose", "abuse", "trauma",
    "diet", "weight loss", "calorie", "obesity", "ozempic",
    "trump", "biden", "election", "politic", "war", "shooting",
    "covid", "outbreak", "virus",
    # Added 4 Nov. A meditation account does not post body composition.
    "muscle", "gym", "burns fat", "fat loss", "workout", "protein",
    "testosterone", "growth hormone", "metabolis", "bodybuild", "six-pack",
]


def rank_headline(h: dict) -> int:
    """-1 refuses. Anything else is a rank among headlines that qualified."""
    title = (h.get("title") or "").lower()
    summary = (h.get("summary") or "").lower()
    blob = f"{title} {summary}"
    if any(bad in blob for bad in NEVER):
        return -1
    if not any(t in blob for t in CORE):
        return -1
    score = sum(3 for t in CORE if t in title)
    score += sum(1 for t in CORE if t in summary)
    score += sum(1 for t in SUPPORT if t in title)
    return max(score, 1)


def pick_news(niche: str, seen: set[str], min_score: int) -> dict | None:
    try:
        heads = rss_feeds.fetch_headlines(niche, limit=40)
    except Exception as exc:                      # a dead feed must not end the run
        log.warning("feed fetch failed: %s", exc)
        return None
    scored = []
    for h in heads:
        if (h.get("url") or h.get("title")) in seen:
            continue
        s = rank_headline(h)
        if s >= min_score:
            scored.append((s, h))
    if not scored:
        return None
    scored.sort(key=lambda p: p[0], reverse=True)
    top = [h for s, h in scored[:5]]
    return random.choice(top)


def pick_evergreen(subjects: list[str], seen: set[str]) -> str:
    fresh = [s for s in subjects if s not in seen]
    return random.choice(fresh or subjects)


# ----------------------------------------------------------------------------
# The brief, trimmed. Melvin's brand_context is capped at 16,000 characters and
# 808's CAROUSEL_BRIEF.md is over 18,000, so the whole file would be silently
# truncated from the end, losing the self-check. The layout sections are also
# wasted here, because his renderer owns layout. So: keep the sections that are
# about VOICE and TRUTH, and put the current positioning in front of them,
# because section 1 of the brief still describes a pre-launch Watch app.
# ----------------------------------------------------------------------------

def build_brand_context(brief_path: Path, positioning_path: Path, keep: list[int], cap: int) -> str:
    parts = []
    if positioning_path.exists():
        parts.append(positioning_path.read_text())

    if brief_path.exists():
        text = brief_path.read_text()
        blocks = re.split(r"(?m)^(?=## \d+\.)", text)
        for b in blocks:
            m = re.match(r"## (\d+)\.", b)
            if m and int(m.group(1)) in keep:
                parts.append(b.rstrip())
    out = "\n\n".join(parts)
    if len(out) > cap:
        log.warning("brand context %d chars, trimming to %d", len(out), cap)
        out = out[:cap]
    return out


# ----------------------------------------------------------------------------

def _canned_deck(topic: str) -> list[dict]:
    """Stand-in copy for --dry-run, shaped like the model's output."""
    return [
        {"main_text": ["Meditation is a habit, not a talent"], "subtitle": ""},
        {"main_text": [], "subtitle": f"On the subject of: {topic}. Most people stop in the first two weeks, and it is rarely because the sitting went badly."},
        {"main_text": [], "subtitle": "Otto glows brighter every day you meditate, and dims on the days you do not. One rest day a week is forgiven."},
        {"main_text": [], "subtitle": "Five minutes counts.\n\nYour apps open once you sit.\n\nSend this to someone who keeps starting over."},
    ]


async def write_caption(topic: str, deck: list[dict], api_key: str, rules: str) -> str:
    """Our own caption pass, because Melvin's takes no brand context.

    `generate_caption(topic, niche, script, api_key)` has no parameter for
    voice rules, so every caption it writes is blind to the brief. That is
    where most rule breaks turned up, and why the closing line kept coming out
    as "follow for more", which could sit under anybody's post.
    """
    import anthropic
    client = anthropic.AsyncAnthropic(api_key=api_key, timeout=120.0, max_retries=2)
    slides = "\n\n".join(f"Slide {i}: {slide_text(s)}" for i, s in enumerate(deck, 1))

    msg = await client.messages.create(
        model="claude-sonnet-5-5",
        max_tokens=1500,
        system="You write Instagram captions for a brand with strict, non-negotiable rules.",
        messages=[{"role": "user", "content": f"""Write the Instagram caption for this carousel.

THE BRAND'S RULES, which are authoritative:
{rules}

THE CAROUSEL:
{slides}

Shape:
1. A first line that earns the tap, in the post's own subject.
2. Two or three sentences of the actual substance. Do not just summarise the
   slides back; give the reader something they can use tonight.
3. A line asking them to save it or send it to a specific kind of person.
4. One sentence tying THIS post back to 808 in the post's own terms. If the
   post is about awe, say what 808 does for someone who wants that feeling
   more often. Never "follow for more", which could sit under anybody's post.
5. Twelve to eighteen hashtags on the last line, mixing the subject with
   meditation and mindfulness. Include #808meditate.

Do NOT write a download line or a link line. One is appended automatically.
Do not name the App Store. There is no waitlist.
No em dashes anywhere. Restructure the sentence instead.

Return only the caption."""}],
    )
    return "".join(b.text for b in msg.content if getattr(b, "type", "") == "text").strip()


async def repair(deck: list[dict], caption: str, failures: list[str],
                 api_key: str, rules: str) -> tuple[list[dict], str]:
    """Hand the breaks back to the model and ask for the smallest fix.

    Worth doing for two reasons. A refusal throws away copy that is usually
    good apart from one word, which is wasteful at Opus prices. And Melvin's
    `generate_caption` takes no brand_context at all, so the caption is written
    with no knowledge of 808's rules and is where most breaks turn up. Rather
    than fork his function, the gate catches it and this fixes it.
    """
    import anthropic
    client = anthropic.AsyncAnthropic(api_key=api_key, timeout=120.0, max_retries=2)
    payload = json.dumps({"slides": deck, "caption": caption}, ensure_ascii=False)
    broken = "\n".join(f"- {f}" for f in failures)

    msg = await client.messages.create(
        model="claude-sonnet-5-5",
        max_tokens=4000,
        system=("You are a careful copy editor for a brand with strict, non-negotiable "
                "rules. You fix rule breaks with the smallest possible edit and you "
                "never introduce new claims."),
        messages=[{"role": "user", "content": f"""This Instagram carousel broke the brand's rules.

THE BREAKS, each naming where it is:
{broken}

THE RULES THAT WERE BROKEN:
{rules}

THE CAROUSEL, as JSON:
{payload}

Rewrite ONLY what is needed to clear every break listed. Keep the same number of
slides, the same JSON shape, the same keys, and the same meaning. Do not improve
anything that was not flagged.

An em dash is fixed by restructuring the sentence, usually into two sentences or
with a colon. Never swap in another dash.

Return ONLY the JSON object, with the keys "slides" and "caption". No commentary,
no code fence."""}],
    )
    text = "".join(b.text for b in msg.content if getattr(b, "type", "") == "text").strip()
    text = re.sub(r"^```(?:json)?|```$", "", text, flags=re.M).strip()
    fixed = json.loads(text)
    if len(fixed.get("slides", [])) != len(deck):
        raise ValueError(f"repair returned {len(fixed.get('slides', []))} slides, expected {len(deck)}")
    return fixed["slides"], fixed.get("caption", caption)


def ensure_cta(caption: str, cta: str) -> str:
    """Put the fixed call to action under the body, above the hashtags.

    Appended rather than asked for. A model writes it differently every time,
    drops it on the run nobody reads, and will happily put an em dash in it.
    This is the one line that has to be identical on every post, so it is not
    generated at all. Idempotent, so a repair pass cannot double it.
    """
    cta = (cta or "").strip()
    if not cta or cta in caption:
        return caption

    # Hashtags belong at the very bottom of an Instagram caption, and the model
    # sometimes writes a research note AFTER them, which used to push the call
    # to action below everything. So the tag lines are lifted out wherever they
    # are, the rest keeps its order, then CTA, then tags.
    tag_lines, body_lines = [], []
    for line in caption.rstrip().split("\n"):
        (tag_lines if line.strip().startswith("#") else body_lines).append(line)

    body = "\n".join(body_lines).strip()
    tags = " ".join(l.strip() for l in tag_lines).strip()
    return "\n\n".join(p for p in (body, cta, tags) if p)


def slugify(s: str, n: int = 48) -> str:
    s = unicodedata.normalize("NFKD", s).encode("ascii", "ignore").decode()
    s = re.sub(r"[^a-zA-Z0-9]+", "-", s).strip("-").lower()
    return s[:n] or "deck"


async def build(cfg: dict, args) -> int:
    anth = os.environ.get("ANTHROPIC_API_KEY", "").strip()
    openai_key = os.environ.get("OPENAI_API_KEY", "").strip()
    if not anth and not args.dry_run:
        log.error("ANTHROPIC_API_KEY is not set. Put it in otto-marketing/.env")
        return 2
    fmt = args.fmt or cfg.get("fmt", "text")
    if args.dry_run:
        fmt = "text"
    if fmt == "photo" and not openai_key:
        log.error("fmt=photo needs OPENAI_API_KEY. Use fmt=text for no image cost.")
        return 2

    state_path = HERE / "state" / "seen.json"
    seen_data = json.loads(state_path.read_text()) if state_path.exists() else {}
    seen = set(seen_data.get("seen", []))

    niche = cfg.get("niche", "wellness")
    brand = cfg.get("brand", "Otto")
    handle = cfg.get("handle", "@OttoMeditates")
    colour = cfg.get("color", "#d4af37")
    platform = cfg.get("platform", "instagram")

    # --- subject -------------------------------------------------------------
    article = None
    source = args.source or cfg.get("source", "auto")
    topic = None
    if source in ("news", "auto"):
        h = pick_news(niche, seen, cfg.get("min_headline_score", 2))
        if h:
            log.info("headline: [%s] %s", h.get("source"), h.get("title"))
            try:
                article = scraper.scrape_article(h["url"])
            except Exception as exc:
                log.warning("scrape failed (%s); using the summary", exc)
                article = {"title": h.get("title", ""), "content": h.get("summary", "")}
            scraped = (article.get("title") or "").strip()
            # ScienceDaily handed back "261014015517.htm". A title with no
            # space, or one that is just a file name, is a failed scrape.
            if (not scraped or " " not in scraped
                    or re.search(r"\.(html?|php|aspx)$", scraped, re.I)):
                log.warning("scraped title looks wrong (%r); using the headline", scraped)
                scraped = h.get("title", "")
                article["title"] = scraped
            topic = scraped
            seen.add(h.get("url") or h.get("title"))
        elif source == "news":
            log.error("no headline passed the relevance gate today")
            return 3
    if topic is None:
        topic = pick_evergreen(cfg.get("evergreen", []), seen)
        seen.add(topic)
        log.info("evergreen subject: %s", topic)

    # --- copy ----------------------------------------------------------------
    brand_context = build_brand_context(
        Path(cfg["brief"]).expanduser(),
        HERE / "positioning.md",
        cfg.get("keep_brief_sections", [2, 9, 10, 12, 13]),
        cfg.get("brand_context_cap", 15500),
    )
    log.info("brand context: %d chars", len(brand_context))

    subject = topic
    if article and article.get("content"):
        # generate_script has no article parameter, but it does take the brand
        # context 808 needs, which generate_news_script does not. So the story
        # rides in as the subject line and the brief still governs the voice.
        subject = f"{topic}. Source reporting: {article['content'][:600]}"

    if args.dry_run:
        deck = _canned_deck(topic)
    else:
        deck = await gscripts.generate_script(
            subject, niche, brand, anth,
            target_count=cfg.get("slides"),
            brand_context=brand_context,
            fmt=fmt,
        )
    log.info("script: %d slides", len(deck))

    caption = ""
    if args.dry_run:
        caption = "Otto glows brighter every day you meditate.\n\n#meditation #mindfulness"
    else:
        try:
            caption = await write_caption(topic, deck, anth, brand_context)
        except Exception as exc:
            log.warning("our caption pass failed (%s); falling back to the generator's", exc)
            try:
                caption = await gcaptions.generate_caption(topic, niche, deck, anth)
            except Exception as exc2:
                log.warning("caption failed: %s", exc2)

    # --- gates, before a single pixel is written -----------------------------
    failures, flags = check_copy(deck, caption)

    attempts = 0
    while failures and attempts < cfg.get("repair_attempts", 2) and not args.dry_run:
        attempts += 1
        log.warning("%d rule break(s), repair pass %d:", len(failures), attempts)
        for f in failures:
            log.warning("  %s", f)
        try:
            deck, caption = await repair(deck, caption, failures, anth, brand_context)
        except Exception as exc:
            log.error("repair pass failed: %s", exc)
            break
        failures, flags = check_copy(deck, caption)
    if attempts and not failures:
        log.info("repaired in %d pass(es), now clean", attempts)

    stamp = datetime.now().astimezone().strftime("%Y-%m-%d")  # local day, not UTC
    slug = slugify(topic)
    if failures:
        bad = HERE / "out" / "rejected" / f"{stamp}-{slug}"
        bad.mkdir(parents=True, exist_ok=True)
        (bad / "why.txt").write_text("\n".join(failures))
        (bad / "deck.json").write_text(json.dumps({"topic": topic, "deck": deck, "caption": caption}, indent=2))
        log.error("REFUSED, %d rule break(s). See %s", len(failures), bad)
        for f in failures:
            log.error("  %s", f)
        state_path.write_text(json.dumps({"seen": sorted(seen)}, indent=2))
        return 1

    caption = ensure_cta(caption, cfg.get("caption_cta", ""))

    out = HERE / "out" / f"{stamp}-{slug}"
    out.mkdir(parents=True, exist_ok=True)

    # --- images, only when the format actually needs them --------------------
    images: dict[int, str] = {}
    if fmt == "photo":
        prompts, _tags = await gprompts.generate_image_prompts(
            deck, niche, anth, platform=platform, brand_context=brand_context
        )
        results, fails = await gimages.generate_images_parallel(
            prompts, str(out / "raw"), openai_key, model=cfg.get("image_model", "gpt-image-1")
        )
        for r in results or []:
            n = r.get("slide_num") or r.get("index") or r.get("slide")
            p = r.get("path") or r.get("output_path") or r.get("file")
            if n and p:
                images[int(n)] = p
        if fails:
            log.warning("%d image(s) failed", len(fails))

    # --- render --------------------------------------------------------------
    written = []
    for i, slide in enumerate(deck, 1):
        dest = out / f"slide-{i:02d}.png"
        goverlay.apply_overlay(
            images.get(i), str(dest), slide, brand, colour, handle,
            i, len(deck), platform=platform, fmt=fmt,
        )
        written.append(dest.name)

    (out / "caption.txt").write_text(caption or "")
    # Save the copy as text too. Reading a deck back off its own PNGs is no way
    # to review it, and the gate's flags name slides this file can show you.
    (out / "deck.json").write_text(json.dumps(
        {"topic": topic, "deck": deck, "caption": caption}, indent=2, ensure_ascii=False))
    (out / "meta.json").write_text(json.dumps({
        "generated": datetime.now(timezone.utc).isoformat(),
        "topic": topic,
        "source": "news" if article else "evergreen",
        "source_url": (article or {}).get("url", ""),
        "fmt": fmt,
        "slides": written,
        "review_flags": flags,
    }, indent=2))

    state_path.write_text(json.dumps({"seen": sorted(seen)}, indent=2))
    log.info("wrote %d slides to %s", len(written), out)
    for f in flags:
        log.info("  review: %s", f)
    return 0


def load_env(path: Path) -> None:
    if not path.exists():
        return
    for line in path.read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        os.environ.setdefault(k.strip(), v.strip().strip('"').strip("'"))


def main() -> int:
    ap = argparse.ArgumentParser(description="Generate one Otto carousel.")
    ap.add_argument("--source", choices=["news", "evergreen", "auto"])
    ap.add_argument("--fmt", choices=["text", "photo"])
    ap.add_argument("--topic", help="force a subject, skipping selection")
    ap.add_argument("--dry-run", action="store_true",
                    help="run everything except the two model calls, using canned copy")
    ap.add_argument("-v", "--verbose", action="store_true")
    args = ap.parse_args()

    logging.basicConfig(
        level=logging.DEBUG if args.verbose else logging.INFO,
        format="%(asctime)s %(levelname)-7s %(message)s",
        handlers=[logging.StreamHandler(sys.stdout),
                  logging.FileHandler(HERE / "logs" / "run.log")],
    )
    load_env(HERE / ".env")
    cfg = json.loads((HERE / "config.json").read_text())
    if args.topic:
        cfg["evergreen"] = [args.topic]
        args.source = "evergreen"
    try:
        return asyncio.run(build(cfg, args))
    except Exception:
        log.exception("run failed")
        return 4


if __name__ == "__main__":
    raise SystemExit(main())
