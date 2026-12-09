#!/usr/bin/env bash
# One-off backfill: tag, publish and release every schema version already on main.
# Delete this file and backfill-releases.yaml once the backfill is verified.
#
# A version is a commit on main where schema/<kind>/package.json first has that version
# (each version was merged as its own commit). Oldest first, per kind. Safe to rerun:
# anything that already exists is skipped.
#
# Env: REGISTRY (npm registry URL), DRY_RUN (default true: only print), GH_TOKEN,
#      GITHUB_REPOSITORY, NPM_TOKEN (optional)
set -euo pipefail

dry=${DRY_RUN:-true}
run() { if [ "$dry" = true ]; then echo "   [dry run] $*"; else "$@"; fi; }

# Own npm config: never use a developer's ~/.npmrc (it maps @wbd to production JFrog).
export NPM_CONFIG_USERCONFIG=$(mktemp)
npm_() { npm --registry "$REGISTRY" "$@"; }  # the flag beats publishConfig.registry in package.json
printf '//%s:_authToken=%s\n' "$(sed -E 's#^[a-z]+://##; s#/*$#/#' <<< "$REGISTRY")" "${NPM_TOKEN:-anonymous}" > "$NPM_CONFIG_USERCONFIG"

for kind in component service; do
  prev_ver=; prev_tag=
  for sha in $(git log origin/main --first-parent --reverse --format=%H -- "schema/$kind/package.json"); do
    IFS=$'\t' read -r name ver main < <(git show "$sha:schema/$kind/package.json" | jq -r '[.name, .version, .main] | @tsv')
    [ "$ver" = "$prev_ver" ] || [ "$ver" = 0.0.0 ] && { prev_ver=$ver; continue; }
    prev_ver=$ver
    tag=$kind-v$ver
    echo "== $tag at ${sha:0:7}"
    dir=$(mktemp -d)
    git archive "$sha" "schema/$kind" | tar -x -C "$dir"

    # tag
    if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
      [ "$(git rev-parse "$tag^{commit}")" = "$sha" ] || { echo "tag $tag points at another commit"; exit 1; }
    else
      run git tag "$tag" "$sha"
      run git push -q origin "refs/tags/$tag"
    fi

    # package
    if npm_ view "$name@$ver" version >/dev/null 2>&1; then
      echo "   package exists"
    else
      run npm_ publish "$dir/schema/$kind" --tag backfill
    fi

    # release: titled "<kind> <version>", schema attached, compare link to the previous version
    if gh release view "$tag" >/dev/null 2>&1; then
      echo "   release exists"
    else
      notes=$(gh api "repos/$GITHUB_REPOSITORY/commits/$sha/pulls" --jq '.[0].body // empty' || true)
      [ -z "$prev_tag" ] || notes+=$'\n\n'"Changes since $prev_tag: https://github.com/$GITHUB_REPOSITORY/compare/$prev_tag...$tag"
      run gh release create "$tag" "$dir/schema/$kind/$main" --title "$kind $ver" --notes "$notes" --verify-tag --latest=false
    fi
    prev_tag=$tag
  done

  # `latest` -> the newest version on main
  [ -z "$prev_tag" ] || { echo "== latest for $kind -> ${prev_tag#*-v}"; run npm_ dist-tag add "$(jq -r .name "schema/$kind/package.json")@${prev_tag#*-v}" latest; }
done
