#!/bin/sh
set -e
cd "$(git rev-parse --show-toplevel)"
export FILTER_BRANCH_SQUELCH_WARNING=1
BASE="$(git rev-parse HEAD~9)"
git filter-branch -f --msg-filter \
  "grep -viE '^Co-authored-by:[[:space:]]*Cursor[[:space:]]*<cursoragent@cursor.com>[[:space:]]*$'" \
  "${BASE}..HEAD"
