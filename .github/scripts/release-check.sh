#!/usr/bin/env bash
# Release check for the schema packages in schema/component/ and schema/service/.
#
# Usage: release-check.sh <base-ref>     e.g. release-check.sh origin/main
#
# For each package:
#   1. the schema must compile and its sample must validate against it
#   2. the sample's schema_version must be v<package version>
#   3. if anything in the package directory changed, the version must be a plain X.Y.Z
#      and higher than the one on the base branch
#
# Writes a markdown report to release-check.md. Exits 1 if any package fails.

base=${1:?usage: release-check.sh <base-ref>}
report=release-check.md
failed=0

# True if $1 is a higher version than $2.
is_higher() {
  [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" = "$1" ]
}

printf '### Schema release check\n\n' > "$report"

for kind in component service; do
  dir=schema/$kind
  pkg=$dir/package.json
  name=$(jq -r .name "$pkg")
  version=$(jq -r .version "$pkg")
  schema=$dir/$(jq -r .main "$pkg")
  sample=$dir/sample/now.yaml
  ajv_args=(-s "$schema" -c ajv-errors --all-errors --strict=false)
  errors=()

  # 1. A schema that doesn't compile can't validate anything, so report only that.
  if ! out=$(npx --no-install ajv compile "${ajv_args[@]}" 2>&1); then
    errors+=("$schema does not compile: $(tail -1 <<< "$out")")
  elif ! out=$(npx --no-install ajv validate "${ajv_args[@]}" -d "$sample" 2>&1); then
    errors+=("$sample does not validate against $schema: $(head -3 <<< "$out" | tr '\n' ' ')")
  fi

  # 2. The sample must declare the version this package releases.
  declared=$(yq .schema_version "$sample")
  if [ "$declared" != "v$version" ]; then
    errors+=("$sample has schema_version '$declared', it must be v$version to match $pkg")
  fi

  # 3. If the package changed, the version must go up. The package does not exist on the
  #    base branch yet when it is new, so `previous` is empty and any valid version is fine.
  previous=
  changed=false
  if ! git diff --quiet "$base"...HEAD -- "$dir"; then
    changed=true
    previous=$(git show "$base:$pkg" 2>/dev/null | jq -r .version)
    if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      errors+=("version $version must be plain X.Y.Z")
    elif [ -n "$previous" ] && ! is_higher "$version" "$previous"; then
      errors+=("files changed: bump the version in $pkg above $previous")
    fi
  fi

  # Report
  if [ ${#errors[@]} -gt 0 ]; then
    failed=1
    printf '**%s** %s → %s: **FAIL**\n' "$kind" "${previous:-$version}" "$version" >> "$report"
    printf -- '- %s\n' "${errors[@]}" >> "$report"
    printf '\n' >> "$report"
  elif [ "$changed" = true ]; then
    printf '**%s** %s → %s: on merge, release `%s@%s` as tag `%s-v%s` (publishing is not enabled yet)\n\n' \
      "$kind" "${previous:-none}" "$version" "$name" "$version" "$kind" "$version" >> "$report"
  else
    printf '**%s** %s: no change\n\n' "$kind" "$version" >> "$report"
  fi
done

cat "$report"
[ -n "${GITHUB_STEP_SUMMARY:-}" ] && cat "$report" >> "$GITHUB_STEP_SUMMARY"
exit "$failed"
