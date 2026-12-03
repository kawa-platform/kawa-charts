#!/usr/bin/env bash
# 🚀 Releases kawa. Asks which components (gateway, studio, operator) to release and how to bump each,
# releases them one at a time with their own `make release VERSION=…` and waits for each Release
# workflow to pass. Then pins the released gateway and studio versions in charts/kawa, bumps its
# version, commits, tags kawa-<version> and pushes, which starts .github/workflows/release.yml.
# The operator is not part of charts/kawa: its release publishes its own kawa-operator chart.
# Finally offers to write the new versions to kawa-demo/versions.env, commit and push it.
#
#   make release
#
# Component repos are bare clones with one worktree per branch, found under KAWA_ROOT (default: the
# workspace root) as kawa-<repo>.git/<worktree>. The worktree with main checked out is used.
# charts/kawa/values.yaml pins each image on one marked line, which is what gets rewritten:
#   tag: "0.1.0"  # kawa-release: gateway
#
# Written for the bash 3.2 that ships with macOS.
set -euo pipefail

# 🎨 colors
BOLD=$'\033[1m'; DIM=$'\033[2m'; RED=$'\033[31m'; GREEN=$'\033[32m'
YELLOW=$'\033[33m'; BLUE=$'\033[34m'; MAGENTA=$'\033[35m'; CYAN=$'\033[36m'; RESET=$'\033[0m'

die()  { printf '%s❌ %s%s\n' "$RED$BOLD" "$*" "$RESET" >&2; exit 1; }
info() { printf '%s%s%s\n' "$CYAN" "$*" "$RESET"; }

ORG=kawa-platform
COMPONENTS=(gateway studio operator)
CHART_PINS=(gateway studio)       # components whose image charts/kawa pins
CHART=kawa
CHART_DIR=charts/$CHART
PIN_FILES=("$CHART_DIR/values.yaml")

# in_chart <component>: whether charts/kawa pins <component>.
in_chart() { local p; for p in "${CHART_PINS[@]}"; do [[ $p == "$1" ]] && return 0; done; return 1; }

# versions <dir> <prefix>: versions of the tags <prefix><x.y.z[-rc.N]>, old -rcN written as -rc.N.
versions() {
  git -C "$1" tag -l "$2*" | sed -n "s/^$2//p" \
    | awk '/^[0-9]+\.[0-9]+\.[0-9]+(-rc\.?[0-9]+)?$/' | sed -E 's/-rc([0-9])/-rc.\1/'
}

# next_version <major|minor|patch|rc> <rc 0|1>, existing versions on stdin.
# Bumps the highest final version (0.0.0 if none). rc gives the next -rc.N of that version.
# Bump "rc" continues the highest release-candidate line instead (0.1.0-rc.2 -> 0.1.0-rc.3).
next_version() {
  local bump=$1 rc=$2 all base maj min pat next n
  all="$(cat)"
  base="$(awk '!/-rc/' <<<"$all" | sort -V | tail -1)"
  IFS=. read -r maj min pat <<<"${base:-0.0.0}"
  case $bump in
    major) next="$((maj + 1)).0.0" ;;
    minor) next="$maj.$((min + 1)).0" ;;
    patch) next="$maj.$min.$((pat + 1))" ;;
    rc)    next="$(awk '/-rc/ { sub(/-.*/, ""); print }' <<<"$all" | sort -V | tail -1)"; rc=1
           [[ -n $next ]] || die "no release candidate to continue" ;;
    *) die "unknown bump: $bump" ;;
  esac
  if [[ $rc == 1 ]]; then
    n="$(awk -v p="$next-rc." 'index($0, p) == 1 { print substr($0, length(p) + 1) }' <<<"$all" | sort -n | tail -1)"
    next="$next-rc.$((${n:-0} + 1))"
  fi
  printf '%s\n' "$next"
}

# unreleased <dir> <tag-glob>: latest matching tag on origin/main (or "none") and the commits after it.
unreleased() {
  local latest
  # Highest version tagged on main; versionsort.suffix sorts x.y.z-rc.N before x.y.z.
  latest="$(git -C "$1" -c versionsort.suffix=-rc tag -l "$2" --merged origin/main --sort=-v:refname | sed -n 1p)"
  latest=${latest:-none}
  printf '%s %s\n' "$latest" "$(git -C "$1" rev-list --count "$(since "$latest")")"
}

# since <latest>: the commit range on origin/main after <latest> ("none" means all of it).
since() { if [[ $1 == none ]]; then echo origin/main; else echo "$1..origin/main"; fi; }

# ask <name> <dir> <latest> <unreleased> <can-skip 0|1> [<next-rc-tag>]:
# sets BUMP (major|minor|patch|rc|use|skip), RC (0|1) and, for use, PIN.
# [r] is offered when <next-rc-tag> is given and continues that release-candidate line.
# [u]se (components only) pins an already tagged version without releasing; asks until the tag exists.
# [l]ist prints the unreleased commits and asks again.
ask() {
  local name=$1 dir=$2 latest=$3 count=$4 can_skip=$5 next_rc=${6:-} choices='[M]ajor [m]inor [p]atch' a
  if [[ -n $next_rc ]]; then choices+=" [r]c → $next_rc"; fi
  if [[ $can_skip == 1 ]]; then choices+=' [u]se existing [s]kip'; fi
  choices+=' [l]ist'
  BUMP=; RC=0
  while [[ -z $BUMP ]]; do
    printf '%s📦 %s%s%s %s(latest %s, %s unreleased commits)%s %s: ' \
      "$CYAN$BOLD" "$GREEN" "$name" "$RESET" "$DIM" "$latest" "$count" "$RESET" "$choices"
    read -r a
    case $a in
      M) BUMP=major ;;
      m) BUMP=minor ;;
      p) BUMP=patch ;;
      r) if [[ -n $next_rc ]]; then BUMP=rc; RC=1; return 0; fi ;;
      s) if [[ $can_skip == 1 ]]; then BUMP=skip; return 0; fi ;;
      u) if [[ $can_skip == 1 ]]; then
           while :; do
             if [[ $latest == none ]]; then
               printf '   %sversion to pin:%s ' "$CYAN" "$RESET"
               read -r a
             else
               printf '   %sversion to pin (enter for %s):%s ' "$CYAN" "$latest" "$RESET"
               read -r a
               a=${a:-$latest}
             fi
             a=${a#v}
             if [[ -n $a ]] && has_tag "$dir" "v$a"; then BUMP=use; PIN=$a; return 0; fi
             printf '   %s👉 no tag v%s in %s; enter an existing version%s\n' "$YELLOW" "$a" "$name" "$RESET"
           done
         fi ;;
      l) git -C "$dir" --no-pager log --oneline --no-decorate "$(since "$latest")" | sed 's/^/     /'
         continue ;;
    esac
    if [[ -z $BUMP ]]; then printf '%s👉 pick one of the letters%s\n' "$YELLOW" "$RESET"; fi
  done
  printf '   %srelease candidate? [y/N]%s ' "$CYAN" "$RESET"
  read -r a
  if [[ $a == y || $a == Y ]]; then RC=1; fi
}

# check_local <dir> <name>: a checkout on local main with no tracked changes. Needs no network.
check_local() {
  local branch
  branch="$(git -C "$1" branch --show-current)"
  [[ $branch == main ]] || die "$2 is not on main (on ${branch:-a detached HEAD}); check out main"
  git -C "$1" diff --quiet HEAD || die "$2 has uncommitted changes"
}

# check_repo <dir> <github-repo>: a checkout of <github-repo> with no tracked changes, on origin/main.
check_repo() {
  git -C "$1" rev-parse --git-dir >/dev/null 2>&1 || die "$1 is not a git checkout"
  [[ "$(git -C "$1" remote get-url origin)" == *"$2"* ]] || die "$1: origin is not $2"
  check_local "$1" "$1"
  [[ "$(git -C "$1" rev-parse HEAD)" == "$(git -C "$1" rev-parse origin/main)" ]] \
    || die "$1 is not on origin/main; check out main and pull"
}

# has_tag <dir> <tag>
has_tag() { git -C "$1" rev-parse -q --verify "refs/tags/$2" >/dev/null; }

# worktree <repo>: the path of the kawa-<repo> worktree with main checked out. Fails when there is none.
worktree() {
  local path
  path="$(git --git-dir="$KAWA_ROOT/kawa-$1.git/.bare" worktree list --porcelain 2>/dev/null \
    | awk '/^worktree /{ p = substr($0, 10) } $0 == "branch refs/heads/main" { print p }')"
  [[ -n $path ]] && printf '%s\n' "$path"
}

# pin_of <component>: the image tag charts/kawa pins for <component>.
pin_of() {
  sed -nE "s/.*tag:[[:space:]]*\"([^\"]*)\"[[:space:]]*# kawa-release: $1\$/\1/p" "${PIN_FILES[@]}"
}

# update_demo <dir>: writes the chart's pins (and the chart version, if the demo uses this chart) to
# <dir>/versions.env, then commits only that file and pushes main. Warns and returns on a problem,
# since the releases themselves are done by then.
update_demo() {
  local dir=$1 sets=() chart
  warn() { printf '%s⚠️  kawa-demo not updated: %s%s\n' "$YELLOW$BOLD" "$*" "$RESET"; }
  git -C "$dir" fetch -q origin main || { warn "fetch failed"; return 0; }
  git -C "$dir" diff --quiet HEAD -- versions.env || { warn "versions.env has uncommitted changes"; return 0; }
  [[ "$(git -C "$dir" rev-parse HEAD)" == "$(git -C "$dir" rev-parse origin/main)" ]] \
    || { warn "it is not on origin/main; check out main and pull"; return 0; }

  sets+=("GATEWAY_VERSION=$(pin_of gateway)" "STUDIO_VERSION=$(pin_of studio)")
  if [[ -n $operator_version ]] && grep -q '^OPERATOR_VERSION=' "$dir/versions.env"; then
    sets+=("OPERATOR_VERSION=$operator_version")
  fi
  chart="$(sed -n 's/^KAWA_CHART=//p' "$dir/versions.env")"
  if [[ $chart == */charts/$CHART ]]; then
    sets+=("KAWA_CHART_VERSION=$chart_next")
  else
    info "ℹ️  KAWA_CHART_VERSION left alone: the demo's KAWA_CHART is $chart, not the $CHART chart"
  fi

  python3 - "$dir/versions.env" "${sets[@]}" <<'PY'
import re, sys
path, sets = sys.argv[1], sys.argv[2:]
text = open(path).read()
for s in sets:
    key, value = s.split('=', 1)
    text, n = re.subn(rf'^{key}=.*$', f'{key}={value}', text, count=1, flags=re.M)
    assert n == 1, f"no {key}= line in {path}"
open(path, 'w').write(text)
PY

  if git -C "$dir" diff --quiet -- versions.env; then
    info "✅ kawa-demo versions.env is already up to date"
    return 0
  fi
  git -C "$dir" --no-pager diff -U0 -- versions.env | sed -n 's/^\([-+][A-Z]\)/   \1/p'
  git -C "$dir" commit -q -m "chore: kawa $chart_next versions" -- versions.env
  git -C "$dir" push -q origin main || { warn "push failed; the commit is local in $dir"; return 0; }
  printf '%s✅ kawa-demo versions.env committed and pushed%s\n' "$GREEN$BOLD" "$RESET"
}

# wait_release <github-repo> <tag>: waits for the Release run of <tag>; exits if it fails.
wait_release() {
  local id='' i url
  for i in $(seq 1 24); do
    id="$(gh run list -R "$1" -w release.yml --branch "$2" -L 1 --json databaseId -q '.[0].databaseId')"
    if [[ -n $id ]]; then break; fi
    sleep 5
  done
  [[ -n $id ]] || die "no Release run for $2 after 2 minutes; see https://github.com/$1/actions"
  url="https://github.com/$1/actions/runs/$id"
  info "⏳ Waiting for $2: $url"
  gh run watch "$id" -R "$1" --exit-status --interval 15 >/dev/null \
    || die "Release of $2 failed: $url (gh run view $id -R $1 --log-failed). Nothing after it was released."
  printf '%s✅ %s released%s\n' "$GREEN$BOLD" "$2" "$RESET"
  RESULTS+=("$2  $url")
}

[[ ${BASH_SOURCE[0]} == "$0" ]] || return 0   # sourced (for testing the functions): stop here

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
KAWA_ROOT="${KAWA_ROOT:-$(cd "$root/../.." && pwd)}"

gh auth status >/dev/null 2>&1 || die "gh is not logged in; run gh auth login"
[[ -f $CHART_DIR/Chart.yaml ]] || die "$CHART_DIR/Chart.yaml not found"
for c in "${CHART_PINS[@]}"; do
  grep -Eq "^[[:space:]]*tag:[[:space:]]*\"[^\"]*\"[[:space:]]*# kawa-release: $c\$" "${PIN_FILES[@]}" \
    || die "$CHART_DIR has no pin line for $c (expected: tag: \"x.y.z\"  # kawa-release: $c)"
done

# 🛑 Fail fast, before any fetch: every checkout must be on main with no tracked changes.
for c in "${COMPONENTS[@]}"; do
  dir="$(worktree "$c")" || die "no kawa-$c worktree on main under $KAWA_ROOT/kawa-$c.git (set KAWA_ROOT)"
  check_local "$dir" "kawa-$c"
done
check_local "$root" "kawa-charts"

info "🔄 Fetching tags..."
git fetch -q origin main --tags
for c in "${COMPONENTS[@]}"; do
  dir="$(worktree "$c")" || die "no kawa-$c worktree on main under $KAWA_ROOT/kawa-$c.git (set KAWA_ROOT)"
  info "🔄 Fetching ${c} tags..."
  git -C "$dir" fetch -q origin main --tags
done

# 🎯 Ask what to release.
printf '\n%s🎯 What do you want to release?%s\n' "$MAGENTA$BOLD" "$RESET"
SELECTED=(); NEXT=(); LATEST=()   # components to release
PINNED=(); PIN_TO=()              # components only re-pinned to an existing version
operator_version=''               # the operator version for kawa-demo: released or picked with [u]se
for c in "${COMPONENTS[@]}"; do
  dir="$(worktree "$c")"
  read -r latest count <<<"$(unreleased "$dir" 'v[0-9]*')"
  next_rc=''
  if [[ $latest == *-rc* ]]; then next_rc="v$(versions "$dir" v | next_version rc 1)"; fi
  ask "$c" "$dir" "$latest" "$count" 1 "$next_rc"
  if [[ $BUMP == skip ]]; then continue; fi
  if [[ $BUMP == use ]]; then
    PINNED+=("$c"); PIN_TO+=("$PIN")
    if [[ $c == operator ]]; then operator_version=$PIN; fi
    continue
  fi
  SELECTED+=("$c"); LATEST+=("$latest")
  NEXT+=("$(versions "$dir" v | next_version "$BUMP" "$RC")")
  if [[ $c == operator ]]; then operator_version=${NEXT[${#NEXT[@]}-1]}; fi
done

read -r latest count <<<"$(unreleased . "$CHART-[0-9]*")"
next_rc=''
if [[ $latest == *-rc* ]]; then next_rc="$CHART-$(versions . "$CHART-" | next_version rc 1)"; fi
ask "$CHART chart" . "$latest" "$count" 0 "$next_rc"
chart_latest=$latest
chart_next="$(versions . "$CHART-" | next_version "$BUMP" "$RC")"
chart_tag="$CHART-$chart_next"

# 🧪 Check everything before pushing anything.
check_repo "$root" "$ORG/kawa-charts"
for ((i = 0; i < ${#SELECTED[@]}; i++)); do
  dir="$(worktree "${SELECTED[$i]}")"
  check_repo "$dir" "$ORG/kawa-${SELECTED[$i]}"
  if has_tag "$dir" "v${NEXT[$i]}"; then die "tag v${NEXT[$i]} already exists in kawa-${SELECTED[$i]}"; fi
done
if has_tag . "$chart_tag"; then die "tag $chart_tag already exists"; fi

# below <dir> <prefix> <version>: a warning when <version>'s x.y.z is lower than the highest tag's.
below() {
  local top
  top="$(versions "$1" "$2" | sed 's/-.*//' | sort -V | tail -1)"
  if [[ -n $top && ${3%%-*} != "$top" && "$(printf '%s\n%s\n' "${3%%-*}" "$top" | sort -V | tail -1)" == "$top" ]]; then
    printf '  %s⚠️  lower than existing %s%s' "$YELLOW" "$top" "$RESET"
  fi
}

# 📋 Plan.
printf '\n%s📋 Release plan%s\n' "$MAGENTA$BOLD" "$RESET"
for ((i = 0; i < ${#SELECTED[@]}; i++)); do
  printf '   %-14s %s → %s%s%s%s\n' "kawa-${SELECTED[$i]}" "${LATEST[$i]}" "$GREEN$BOLD" "v${NEXT[$i]}" "$RESET" \
    "$(below "$(worktree "${SELECTED[$i]}")" v "${NEXT[$i]}")"
done
for ((i = 0; i < ${#PINNED[@]}; i++)); do
  if in_chart "${PINNED[$i]}"; then
    current="$(pin_of "${PINNED[$i]}")"
    printf '   %-14s pin %s → %s%s%s %s(no release)%s\n' "kawa-${PINNED[$i]}" "${current:-none}" \
      "$GREEN$BOLD" "${PIN_TO[$i]}" "$RESET" "$DIM" "$RESET"
  else
    printf '   %-14s use %s%s%s %s(no release, for kawa-demo)%s\n' "kawa-${PINNED[$i]}" \
      "$GREEN$BOLD" "${PIN_TO[$i]}" "$RESET" "$DIM" "$RESET"
  fi
done
printf '   %-14s %s → %s%s%s%s\n' "chart $CHART" "$chart_latest" "$GREEN$BOLD" "$chart_tag" "$RESET" \
  "$(below . "$CHART-" "$chart_next")"
printf '\n%s🤔 Tag and push all of this to origin? [y/N] %s' "$MAGENTA$BOLD" "$RESET"
read -r ok
[[ $ok == y || $ok == Y ]] || { printf '%s🛑 cancelled, nothing pushed%s\n' "$YELLOW" "$RESET"; exit 1; }

# 🚢 Components first, one at a time, each waiting for its Release workflow.
RESULTS=()
for ((i = 0; i < ${#SELECTED[@]}; i++)); do
  c="${SELECTED[$i]}"
  printf '\n%s🏷️  Releasing kawa-%s v%s%s\n' "$BLUE$BOLD" "$c" "${NEXT[$i]}" "$RESET"
  make -s -C "$(worktree "$c")" release VERSION="${NEXT[$i]}"
  wait_release "$ORG/kawa-$c" "v${NEXT[$i]}"
done

# 📌 Then the chart: pin what was released or picked with [u]se, bump its version, tag and push.
printf '\n%s📌 Releasing chart %s%s\n' "$BLUE$BOLD" "$chart_tag" "$RESET"
pins=()
for ((i = 0; i < ${#SELECTED[@]}; i++)); do
  if in_chart "${SELECTED[$i]}"; then pins+=("${SELECTED[$i]}=${NEXT[$i]}"); fi
done
for ((i = 0; i < ${#PINNED[@]}; i++)); do
  if in_chart "${PINNED[$i]}"; then pins+=("${PINNED[$i]}=${PIN_TO[$i]}"); fi
done
python3 - "$CHART_DIR" "$chart_next" ${pins[@]+"${pins[@]}"} <<'PY'
import re, sys
chart_dir, version, pins = sys.argv[1], sys.argv[2], sys.argv[3:]

path = f"{chart_dir}/Chart.yaml"
text = open(path).read()
text, n = re.subn(r'^version:.*$', f'version: {version}', text, count=1, flags=re.M)
assert n == 1, f"no version line in {path}"
open(path, 'w').write(text)

# Pin lines: image tags in values.yaml.
paths = [f"{chart_dir}/values.yaml"]
texts = {p: open(p).read() for p in paths}
for pin in pins:
    name, tag = pin.split('=', 1)
    pattern = rf'^(\s*tag:\s*)"[^"]*"(\s*# kawa-release: {re.escape(name)})$'
    found = 0
    for p in paths:
        texts[p], n = re.subn(pattern, rf'\g<1>"{tag}"\g<2>', texts[p], flags=re.M)
        found += n
    assert found == 1, f"expected one pin line for {name} in {chart_dir}, found {found}"
for p in paths:
    open(p, 'w').write(texts[p])
PY

# 📦 Commit only the chart files, whatever else is changed in the working tree.
git commit -q -m "release: $CHART $chart_next" -- "$CHART_DIR/Chart.yaml" "$CHART_DIR/values.yaml"
git tag -a "$chart_tag" -m "$chart_tag"
git push -q origin main
git push -q origin "$chart_tag"
wait_release "$ORG/kawa-charts" "$chart_tag"

printf '\n%s🎉 Released%s\n' "$GREEN$BOLD" "$RESET"
for r in "${RESULTS[@]}"; do printf '   %s\n' "$r"; done

# 🎪 Optionally carry the chart's pins over to kawa-demo/versions.env.
demo="$(worktree demo)" || demo=''
if [[ -n $demo && -f $demo/versions.env ]]; then
  printf '\n%s🎪 Update kawa-demo versions.env with these versions, commit and push? [y/N] %s' "$MAGENTA$BOLD" "$RESET"
  read -r ok
  if [[ $ok == y || $ok == Y ]]; then update_demo "$demo"; fi
fi
