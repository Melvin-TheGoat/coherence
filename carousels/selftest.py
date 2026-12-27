#!/usr/bin/env python3
"""Checks everything that does not cost an API call. Run it after any edit."""
import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import json, run

ok = True
def check(name, cond, detail=""):
    global ok
    print(f"  {'PASS' if cond else 'FAIL'}  {name}{(' :: ' + detail) if detail and not cond else ''}")
    if not cond: ok = False

print("copy gate, decks that must be REFUSED")
bad = [
  ("em dash",        [{"subtitle": "Meditation works — and we can prove it."}]),
  ("brainwaves",     [{"subtitle": "808 reads your brainwaves while you sit."}]),
  ("HRV",            [{"subtitle": "Track your HRV every session."}]),
  ("health claim",   [{"subtitle": "It cures anxiety in two weeks."}]),
  ("invented users", [{"subtitle": "Join 50,000 meditators today."}]),
  ("ratings",        [{"subtitle": "Rated 4.9 stars by our community."}]),
  ("23 minutes",     [{"subtitle": "It takes 23 minutes to refocus."}]),
  ("App Store",      [{"subtitle": "Get it on the App Store now."}]),
  ("proven",         [{"subtitle": "Scientifically proven to calm you down."}]),
  ("transform",      [{"subtitle": "This will transform your mornings."}]),
  ("48%",            [{"subtitle": "48% fewer cardiac events."}]),
  ("in main_text",   [{"main_text": ["Rewire your brain"], "subtitle": ""}]),
  ("in the caption", [{"subtitle": "A calm morning."}]),
  # Learned on the first real run, 4 Nov. 808 shipped a year ago; brief
  # section 12 still told the model to push a waitlist, and it obeyed.
  ("waitlist",       [{"subtitle": "Join the waitlist at meditate808.com"}]),
  # Claiming to READ these is the lie the product can be caught in.
  ("reads brainwaves",  [{"subtitle": "808 reads your brainwaves while you sit."}]),
  ("tracks theta",      [{"subtitle": "It tracks theta all session long."}]),
  ("measures the ns",   [{"subtitle": "We measure your nervous system state."}]),
  ("treats anxiety",    [{"subtitle": "A daily sit treats anxiety over time."}]),
  ("prevents burnout",  [{"subtitle": "Ten minutes a day prevents burnout."}]),
]
for name, deck in bad:
    cap = "Download now and optimize your life." if name == "in the caption" else ""
    fails, _ = run.check_copy(deck, cap)
    check(name, bool(fails), "slipped through")

print("\ncopy gate, true product language that must NOT be refused")
# The brief says these words "print a warning", not that they are banned. The
# tones really are paced to brainwave rhythms; that is a feature, not a claim.
for name, deck, want_flag in [
    ("brainwave-paced tones", [{"subtitle": "Use the brainwave-paced tones, or bring your own audio."}], True),
    ("432 and 528 Hz tunings", [{"subtitle": "Traditional tunings at 432, 528, 852 and 963 Hz."}], False),
    # "treat it as a Tuesday" tripped the health-claim rule on 4 Nov.
    ("treat it as a Tuesday", [{"subtitle": "A day off is part of it. Treat it as a Tuesday, not a verdict."}], False),
    ("a healing practice", [{"subtitle": "People have called it a healing practice for centuries."}], False),
]:
    fails, fl = run.check_copy(deck, "")
    check(name + " passes", not fails, "; ".join(fails))
    if want_flag:
        check(name + " is flagged for review", bool(fl))

print("\ncopy gate, a clean deck that must PASS")
clean = [
  {"main_text": ["Meditation is a habit, not a talent"], "subtitle": ""},
  {"main_text": [], "subtitle": "Most people stop in the first two weeks. Otto glows brighter every day you meditate, so there is something to come back to."},
  {"main_text": [], "subtitle": "Five minutes counts.\n\nYour apps open once you sit.\n\nSend this to someone who keeps starting over."},
]
fails, flags = run.check_copy(clean, "Otto glows brighter every day you meditate.")
check("clean deck passes", not fails, "; ".join(fails))

print("\nflags that must NOT fire (false positives seen on 4 Nov)")
approved = [{"subtitle": "Killingsworth and Gilbert found that 46.9% of waking moments are "
                         "spent thinking about something else, across 2,250 adults. "
                         "That is research on meditation, not on 808, and none of it is "
                         "medical advice."}]
f, fl = run.check_copy(approved, "")
check("an approved figure with its caveat passes", not f, "; ".join(f))
check("and is not flagged", not fl, "; ".join(fl))
unapproved = [{"subtitle": "A new study found meditation cut stress by 73%."}]
f2, fl2 = run.check_copy(unapproved, "")
check("an unapproved figure is still flagged", bool(fl2))

print("\nthe fixed call to action")
cta = json.loads((Path(run.HERE) / "config.json").read_text())["caption_cta"]
check("names 808 Meditate", "808 Meditate" in cta)
f, _ = run.check_copy([], cta)
check("clears every gate itself", not f, "; ".join(f))
body = "A line about the post.\n\n#meditation #calm"
once = run.ensure_cta(body, cta)
check("lands above the hashtags", once.index(cta) < once.index("#meditation"))
check("keeps the body first", once.index("A line about") < once.index(cta))
check("is idempotent", run.ensure_cta(once, cta) == once)
check("works with no hashtags", run.ensure_cta("Body only.", cta).endswith(cta))
check("no em dash in it", not any(d in cta for d in run.DASHES))

print("\nrelevance gate")
cases = [
  # The one that got through on 4 Nov and produced a #gym post.
  ("Scientists discover how deep sleep builds muscle, burns fat, and boosts the brain", False),
  ("The hidden health impact of growing up with ADHD traits", False),
  ("Yale scientists discover how stress changes the brain to make memories stronger", False),
  ("A new study on sleep and heart health", False),
  ("Meditation improved sleep quality in a randomized trial", True),
  ("Beverly Whipple Has Died. She Introduced the G-Spot to the Mainstream.", False),
  ("The hidden health impact of growing up with ADHD traits", False),
  ("Why Cancer Biomarker Testing Is Personal for Mark-Paul Gosselaar", False),
  ("A simple breathing practice to calm stress in two minutes", True),
  ("How daily meditation changes your attention, according to new research", True),
  ("Ozempic and weight loss: what the new data says", False),
]
for title, want in cases:
    got = run.rank_headline({"title": title, "summary": ""}) >= 2
    check(f"{'accept' if want else 'reject'}: {title[:46]}", got == want)

print("\nbrand context")
cfg = json.loads((Path(run.HERE) / "config.json").read_text())
ctx = run.build_brand_context(Path(cfg["brief"]).expanduser(),
                              run.HERE / "positioning.md",
                              cfg["keep_brief_sections"], cfg["brand_context_cap"])
check("brief found", len(ctx) > 4000, f"only {len(ctx)} chars")
check(f"fits under the 16000 cap ({len(ctx)} chars)", len(ctx) < 16000)
check("carries the em dash rule", "NO EM DASHES" in ctx)
check("carries current positioning", "Otto glows brighter" in ctx)
check("drops the stale pre-launch section", "waitlist open" not in ctx)
check("drops layout sections", "## 4. Typography" not in ctx)

print("\n" + ("ALL GOOD" if ok else "SOMETHING FAILED"))
sys.exit(0 if ok else 1)
