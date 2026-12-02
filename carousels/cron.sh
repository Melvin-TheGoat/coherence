#!/bin/zsh
# One carousel, then rebuild the queue page. Called by launchd; safe by hand.
set -u
cd "$HOME/Documents/otto-marketing"
PY="$HOME/Documents/carousel-generator-v2/.venv/bin/python"
# Keep the Instagram token alive. It expires 60 days after it is issued and
# refreshing buys another 60, so a weekly touch means it never dies and nobody
# ever has to log in to the Meta dashboard again. No-op with no token set.
"$PY" publish.py --refresh-if-stale 2>/dev/null

"$PY" run.py "$@"
code=$?
"$PY" review.py >/dev/null
exit $code
