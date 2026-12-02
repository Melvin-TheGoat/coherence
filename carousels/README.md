# Otto's carousel runner

One Instagram carousel a day for @OttoMeditates, unattended, reviewed by you
in a weekly sitting rather than a daily one.

## What this is, and what it is not

The engine is **Melvin's `carousel-generator-v2`** (`~/Documents/carousel-generator-v2`),
specifically its `generator/` package: the RSS feeds, the script model, the
image models, the overlay renderer, Otto's avatar and the 808 closing slide.
He already built 808 into it on 11 October: the Otto brand, the gold, the
verified lockup, a wellness feed set and a text-card format.

This folder is the 808 half:

- picks a subject that is actually ours, instead of whatever a health feed
  published that morning,
- hands the model `marketing/CAROUSEL_BRIEF.md` as authoritative voice rules,
- renders through Melvin's overlay,
- **refuses** to publish a deck that breaks a rule in that brief.

It does not use his FastAPI app, Supabase, Stripe, Redis or the arq worker.
Those are the SaaS wrapper around `generator/`. A cron job needs none of them,
and skipping them is why this runs on a Mac with no Docker, no Homebrew and no
admin password.

## Setup, once

```bash
cp .env.example .env
```

Put an `ANTHROPIC_API_KEY` in `.env`. That is the only thing required. The
default format is `text`, which renders black type cards with Otto's lockup and
spends nothing on image generation. `OPENAI_API_KEY` is only needed if you
switch `fmt` to `photo`.

## Run

```bash
./cron.sh                       # one carousel, today's subject
./cron.sh --dry-run             # everything except the two model calls, free
./cron.sh --source evergreen    # ignore the news feeds
./cron.sh --topic "why streaks break"
./cron.sh --fmt photo           # AI photography behind the type, costs credits
```

Output lands in `out/YYYY-MM-DD-slug/`: numbered slide PNGs at 1080x1350,
`caption.txt`, and `meta.json` carrying the subject, the source and any review
flags. A deck that fails a gate goes to `out/rejected/` with a `why.txt` and
nothing reaches `out/`. Silence is the right failure here. A missing carousel
costs a day; a bad one costs the account.

## Schedule it

```bash
cp com.lockout.otto-carousel.plist ~/Library/LaunchAgents/
launchctl load ~/Library/LaunchAgents/com.lockout.otto-carousel.plist
```

7am daily. Unload with `launchctl unload` and the same path. Do not load it
until the API key is in `.env`, or it will log a failure every morning.

## Review the queue

```bash
./review.py --open
```

Builds `out/review.html`: every deck waiting, with its slides, its caption,
anything the gates flagged for a human, and the one command that posts it.
Refused decks sit at the bottom with the reason and the copy they tried to
write. Already-posted ones drop below those, so the top of the page is only
what still needs you. `cron.sh` rebuilds it after every run, so it is never
stale.

This is the frontend. Melvin's repo does ship a full Next.js one, but it talks
to his FastAPI backend through Supabase auth, so running it means bringing back
Supabase, Redis and the whole SaaS wrapper. For one person approving one
carousel a day, a page is the right size.

## Posting to Instagram

```bash
./publish.py out/2026-11-04-some-deck --dry-run   # validate, upload nothing
./publish.py out/2026-11-04-some-deck --yes       # actually post
./publish.py --refresh-token                      # extend the 60 day token
```

**It never posts without `--yes`, and the daily job never calls it.** Posting
is public and irreversible, so it stays a deliberate act. If you later want it
fully hands-off, add a second launchd job that calls `publish.py` on the newest
unpublished folder. Nothing in the code stops that. The decision is yours, not
the tool's.

### What Meta actually requires

Checked against Meta's own docs, not recalled:

- **No App Review.** Review is for Advanced Access, which means posting on
  behalf of strangers. Posting to your own account runs on **Standard Access,
  which Business apps get automatically**, because the account holds a role on
  the app. This is the thing most guides get wrong.
- **No Facebook Page.** The Instagram Login path uses an Instagram user token
  on `graph.instagram.com` and needs no Page.
- The account must be **Professional** (Business or Creator). Switch it in the
  Instagram app under Settings, Account type.
- Permissions `instagram_business_basic` and `instagram_business_content_publish`.
- Images must be **JPEG at a public URL**. Meta fetches them server side, so a
  local file will not do. Our slides render as PNG, so `publish.py` converts
  and uploads before it posts.
- 50 to 100 published posts per 24 hours. One carousel counts as one post.

### Setting it up, once

1. **Melvin creates the Meta app.** developers.facebook.com, type Business, add
   the Instagram product with Instagram Login, then add both of you as admins.
   This is on him because Meta dev registration was geo-blocked for Aziz back in
   July. It is the same app ID already owed for the Instagram Stories handoff in
   808 itself, so this unblocks two features at once.
2. **Switch the posting account to Professional** in the Instagram app.
3. In the Meta app, under Instagram, generate a token for the connected account
   and copy the **Instagram user ID** and the **long-lived token** into `.env`.
4. **Somewhere public to host the slides.** Cloudflare R2 has a free tier and is
   S3-compatible, so the generator's existing uploader works against it
   unchanged. Fill in the four `AWS_*` and `S3_BUCKET` values.
5. `./publish.py <a folder> --dry-run` to check, then `--yes` on a real one.

### The token expires

Long-lived Instagram tokens last 60 days. `./publish.py --refresh-token` prints
a fresh one. Put a reminder in your calendar, because the failure is silent and
you will not notice until a post does not go out.

## The gates

**Relevance.** The wellness feeds are broad health news. The first live fetch
returned a G-spot obituary, a cancer story and an ADHD piece, none of which
belong under @OttoMeditates. A headline has to score on 808's own subjects and
hit none of the never list before it is used.

**Copy.** Mirrors `CAROUSEL_BRIEF.md` section 2 and section 13, and takes the
same stance as `tools/carousel.swift`: refuse rather than warn, because a
warning in an unattended pipeline is a thing nobody reads. Em dashes, brainwave
and HRV claims, health outcome claims, invented user counts and ratings, the 23
minute stat, the 48% figure and "scientifically proven" all stop the run and
name the slide.

Softer judgement calls, like a research claim needing the "this is about
meditation, not about 808" caveat, are written into `meta.json` as review flags
rather than blocking.

## Self-test

```bash
~/Documents/carousel-generator-v2/.venv/bin/python selftest.py
```

Checks both gates and the brand context assembly. Costs nothing. Run it after
editing a rule. It has already caught two live bugs: a pattern that could never
fire because it carried uppercase against lowercased text, and one that missed
the plural in "4.9 stars".

## Things worth knowing

- **The brief is truncated at 16,000 characters** by Melvin's
  `sanitize_input`, and `CAROUSEL_BRIEF.md` is now 18,247. So this passes
  selected sections rather than the whole file: voice, citable research,
  testimonials, CTAs and the self-check. Layout sections are dropped because
  his renderer owns layout.
- **Section 1 of the brief is stale.** It still says pre-launch, waitlist
  open, requires an Apple Watch, 17 awards. `positioning.md` here replaces it
  and the old Watch-era hook bank. Fixing the brief itself is the better
  long-term answer.
- **The handle does not match.** The brief says @808meditate; Melvin's build
  says @OttoMeditates. Set whichever is real in `config.json`.
- `state/seen.json` stops a subject or an article repeating. Delete it to
  start the rotation over.
