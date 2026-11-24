#!/bin/zsh
# Bumps ./VERSION and adds a dated CHANGELOG.md stub for it (fill in the bullets before building).
#
#   scripts/bump-version.sh patch    fixes:    0.5.0 → 0.5.1
#   scripts/bump-version.sh minor    features: 0.5.1 → 0.6.0
set -euo pipefail
cd "$(dirname "$0")/.."
KIND="${1:-}"
[[ "$KIND" == patch || "$KIND" == minor ]] || { echo "usage: $0 patch|minor" >&2; exit 2; }
OLD="$(tr -d ' \n' < VERSION)"
IFS=. read -r MA MI PA <<< "$OLD"
if [[ "$KIND" == minor ]]; then NEW="$MA.$((MI + 1)).0"; else NEW="$MA.$MI.$((PA + 1))"; fi
if grep -q "^## \[$NEW\]" CHANGELOG.md; then echo "CHANGELOG.md already has $NEW" >&2; exit 1; fi
TODAY="$(date +%Y-%m-%d)"
STUB="## [$NEW] - $TODAY

### 简体中文
- 

### English
- 
"
# Insert before the first version heading.
python3 - "$STUB" <<'PY'
import sys
p = "CHANGELOG.md"
s = open(p, encoding="utf-8").read()
i = s.find("\n## [")
s = s + "\n" + sys.argv[1] if i < 0 else s[:i + 1] + sys.argv[1] + "\n" + s[i + 1:]
open(p, "w", encoding="utf-8").write(s)
PY
print -r -- "$NEW" > VERSION
scripts/gen-version.sh
echo "VERSION $OLD → $NEW; fill in the CHANGELOG.md entry before scripts/make-app.sh"
