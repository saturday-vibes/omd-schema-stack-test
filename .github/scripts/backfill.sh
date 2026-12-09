#!/usr/bin/env bash
# One-off backfill: tag, publish and release every schema version that is already on main.
# Removed again once the backfill is verified.
#
# A version is a commit on main (first parent) where schema/<kind>/package.json first has that
# version. Everything is found from main's history, so it does not matter how the versions
# were merged. Safe to rerun: a tag, a published version or a release that already exists is
# skipped. Per kind it works oldest to newest.
#
# Env:
#   REGISTRY            npm registry URL to publish to (required)
#   DRY_RUN             true (default) only reports and runs `npm publish --dry-run`
#   KIND                all (default) | component | service
#   FROM, TO            optional version bounds, inclusive. FROM=TO=1.4.3 does just 1.4.3
#   NPM_TOKEN           token for the registry (optional)
#   GH_TOKEN, GITHUB_REPOSITORY   as in GitHub Actions
#
# Writes a report to backfill-report.md. Exits 1 if anything is wrong (non-dry runs verify
# every version they touched).

set -uo pipefail

registry=${REGISTRY:?REGISTRY is required}
dry=${DRY_RUN:-true}
kind_filter=${KIND:-all}
from=${FROM:-}
to=${TO:-}
repo=${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}
ref=origin/main

work=$(mktemp -d)
report=backfill-report.md
failures=0
latest_lines=

# Own npm config, so a developer's ~/.npmrc (which maps @wbd to production JFrog) is never used.
host=${registry#*://}
npmrc=$work/npmrc
printf 'registry=%s\n//%s:_authToken=%s\n' "$registry" "${host%/}/" "${NPM_TOKEN:-anonymous}" > "$npmrc"
npm_() { npm --userconfig "$npmrc" --registry "$registry" "$@"; }

# True if $1 is within [FROM, TO].
in_range() {
  [ -z "$from" ] || [ "$(printf '%s\n%s\n' "$from" "$1" | sort -V | head -1)" = "$from" ] || return 1
  [ -z "$to" ]   || [ "$(printf '%s\n%s\n' "$to" "$1" | sort -V | tail -1)" = "$to" ]
}

# "<version> <commit>" per version of a kind, oldest first, from main's history.
discover() {
  local kind=$1 prev= c v
  for c in $(git log "$ref" --first-parent --reverse --format=%H -- "schema/$kind/package.json"); do
    v=$(git show "$c:schema/$kind/package.json" | jq -r .version)
    [ "$v" = "$prev" ] && continue
    prev=$v
    [ "$v" = 0.0.0 ] && continue
    echo "$v $c"
  done
}

fail() { failures=$((failures + 1)); echo "::error::$*"; }

printf '### Backfill report\n\n' > "$report"
printf 'registry `%s`, dry run: **%s**, kind: %s, range: %s to %s\n\n' \
  "$registry" "$dry" "$kind_filter" "${from:-first}" "${to:-last}" >> "$report"
printf '| kind | version | commit | tag | npm | release |\n|---|---|---|---|---|---|\n' >> "$report"

for kind in component service; do
  [ "$kind_filter" = all ] || [ "$kind_filter" = "$kind" ] || continue

  all=$(discover "$kind")
  [ -n "$all" ] || { echo "no versions found for $kind"; continue; }
  # Sanity: history order must be version order.
  [ "$(cut -d' ' -f1 <<< "$all")" = "$(cut -d' ' -f1 <<< "$all" | sort -V)" ] \
    || { fail "$kind: versions on main are not in ascending order"; continue; }

  max=$(tail -1 <<< "$all" | cut -d' ' -f1)
  prev_tag=
  processed=0

  while read -r ver sha; do
    tag=$kind-v$ver
    this_prev=$prev_tag
    prev_tag=$tag
    in_range "$ver" || continue
    processed=$((processed + 1))

    pkg=$(git show "$sha:schema/$kind/package.json" | jq -r .name)
    file=$(git show "$sha:schema/$kind/package.json" | jq -r .main)
    stage=$work/$tag
    mkdir -p "$stage"
    git archive "$sha" "schema/$kind" | tar -x -C "$stage"
    pkgdir=$stage/schema/$kind
    echo "== $tag ($sha)"

    # 1. tag
    existing=$(git rev-parse -q --verify "refs/tags/$tag^{commit}" || true)
    if [ -n "$existing" ]; then
      if [ "$existing" = "$sha" ]; then tag_s=exists
      else tag_s="WRONG COMMIT"; fail "$tag points at $existing, expected $sha"; fi
    elif [ "$dry" = true ]; then tag_s="would create"
    elif git tag "$tag" "$sha" && git push -q origin "refs/tags/$tag"; then tag_s=created
    else tag_s=FAILED; fail "could not create tag $tag"; fi

    # 2. package
    if npm_ view "$pkg@$ver" version >/dev/null 2>&1; then
      npm_s=exists
    elif [ "$dry" = true ]; then
      if (cd "$pkgdir" && npm_ publish --dry-run --tag backfill >/dev/null 2>&1); then npm_s="would publish"
      else npm_s="DRY RUN FAILED"; fail "npm publish --dry-run failed for $pkg@$ver"; fi
    elif (cd "$pkgdir" && npm_ publish --tag backfill >/dev/null 2>"$work/npm.err"); then
      npm_s=published
    else
      npm_s=FAILED; fail "npm publish failed for $pkg@$ver: $(tail -1 "$work/npm.err")"
    fi

    # 3. release (title "<kind> <version>", schema attached, compare link to the previous version)
    if gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then
      rel_s=exists
    elif [ "$dry" = true ]; then
      rel_s="would create"
    elif [ "$tag_s" != created ] && [ "$tag_s" != exists ]; then
      rel_s=skipped
    else
      notes=$work/$tag.md
      gh api "repos/$repo/commits/$sha/pulls" --jq '.[0].body // empty' > "$notes" 2>/dev/null || true
      if [ -n "$this_prev" ]; then
        printf '\n\nChanges since %s: https://github.com/%s/compare/%s...%s\n' "$this_prev" "$repo" "$this_prev" "$tag" >> "$notes"
      fi
      if gh release create "$tag" "$pkgdir/$file" --repo "$repo" --title "$kind $ver" \
           --notes-file "$notes" --verify-tag --latest=false >/dev/null 2>"$work/gh.err"; then
        rel_s=created
      else
        rel_s=FAILED; fail "could not create release $tag: $(tail -1 "$work/gh.err")"
      fi
    fi

    # Verify what a real run touched: tag commit, release asset, published schema bytes.
    if [ "$dry" != true ]; then
      [ "$(git rev-parse -q --verify "refs/tags/$tag^{commit}" || true)" = "$sha" ] || { tag_s="$tag_s, VERIFY FAILED"; fail "verify: tag $tag"; }
      gh release view "$tag" --repo "$repo" --json assets --jq '.assets[].name' | grep -qx "$file" \
        || { rel_s="$rel_s, VERIFY FAILED"; fail "verify: release $tag has no $file"; }
      mkdir -p "$work/pack"
      if (cd "$work/pack" && npm_ pack "$pkg@$ver" --silent >/dev/null 2>&1) ; then
        tarball=$(ls "$work/pack"/*.tgz | head -1)
        got=$(tar -xOzf "$tarball" "package/$file" | shasum -a 256 | cut -d' ' -f1)
        want=$(git show "$sha:schema/$kind/$file" | shasum -a 256 | cut -d' ' -f1)
        rm -f "$work/pack"/*.tgz
        [ "$got" = "$want" ] || { npm_s="$npm_s, VERIFY FAILED"; fail "verify: published $pkg@$ver differs from $file at $sha"; }
      else
        npm_s="$npm_s, VERIFY FAILED"; fail "verify: could not download $pkg@$ver"
      fi
    fi

    printf '| %s | %s | `%s` | %s | %s | %s |\n' "$kind" "$ver" "${sha:0:7}" "$tag_s" "$npm_s" "$rel_s" >> "$report"
  done <<< "$all"

  # 4. `latest` -> newest version of the kind. Only when the run reaches the newest version, and
  #    never moves it backwards.
  [ "$processed" -gt 0 ] || continue
  if [ -n "$to" ] && [ "$(printf '%s\n%s\n' "$to" "$max" | sort -V | tail -1)" != "$to" ]; then
    echo "latest for $kind not touched (range stops before $max)"
    continue
  fi
  pkg=$(git show "$ref:schema/$kind/package.json" | jq -r .name)
  current=$(npm_ view "$pkg" dist-tags.latest 2>/dev/null || true)
  if [ "$current" = "$max" ]; then
    latest_s="already $max"
  elif [ -n "$current" ] && [ "$(printf '%s\n%s\n' "$current" "$max" | sort -V | tail -1)" = "$current" ]; then
    latest_s="left at $current (newer than $max)"
  elif [ "$dry" = true ]; then
    latest_s="would set to $max"
  elif npm_ dist-tag add "$pkg@$max" latest >/dev/null 2>&1 \
       && [ "$(npm_ view "$pkg" dist-tags.latest 2>/dev/null)" = "$max" ]; then
    latest_s="set to $max"
  else
    latest_s=FAILED; fail "could not set latest for $pkg to $max"
  fi
  latest_lines+=$(printf -- '- `latest` for **%s**: %s\n' "$pkg" "$latest_s")$'\n'
done

[ -z "$latest_lines" ] || printf '\n%s' "$latest_lines" >> "$report"

[ "$failures" -eq 0 ] && printf '\nResult: **OK**\n' >> "$report" || printf '\nResult: **%s problem(s)**, see the log\n' "$failures" >> "$report"
cat "$report"
[ -z "${GITHUB_STEP_SUMMARY:-}" ] || cat "$report" >> "$GITHUB_STEP_SUMMARY"
[ "$failures" -eq 0 ]
