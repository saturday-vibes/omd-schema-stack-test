# omd-schema

Home of the OMD schemas. Each kind is its own npm package with its own version,
published to JFrog Artifactory (`wbd-npm`).

```
schema/
  component/
    package.json        @wbd/omd-schema-component, version = schema version
    OmdComponent.json   the schema
    sample/now.yaml     example component now.yaml, validates against the schema
    README.md           shown on the package page
  service/
    package.json        @wbd/omd-schema-service
    OmdService.json
    sample/now.yaml
    README.md
package.json            dev tooling only (ajv-cli, ajv-errors), private
.nvmrc                  node version for CI and local runs
```

There is no build step: each package publishes its files as they are
(`main` and `sample/now.yaml`, plus `package.json` and `README.md`, which npm
always includes).

> **Nothing publishes or tags yet, and the schemas are empty placeholders
> (version `0.0.0`).** Only the structure and the pull request checks exist.
> Backfilling the existing versions, the release workflow and the first real
> release follow in separate PRs.

## Changing a schema

In one PR:

1. Edit the schema (`schema/component/OmdComponent.json` or `schema/service/OmdService.json`).
2. Bump `version` in that package's `package.json`. It must be a plain `X.Y.Z`.
3. Update `sample/now.yaml` so it still validates, and set its `schema_version`
   to `v` plus the new version (for `1.4.5`: `schema_version: v1.4.5`).
4. Title the PR as a conventional commit, e.g. `feat(CEA-12345): add edge-function type`.
   The title is the line that appears in the generated release notes.

A PR can change both kinds. A README-only change needs no bump; it goes out with
the next release.

## Pull request checks

[`pull-request-checks.yaml`](.github/workflows/pull-request-checks.yaml) runs on
every PR. It sits alongside `dot-omd-validate-transform`, which validates this
repo's own `.omd/` files.

| Check | Fails when |
| --- | --- |
| **PR Title Check** | the title isn't `type(scope): description` (conventional commits) |
| **Version bump** | a file a package ships (`package.json` or anything in `files`) changed, and the version isn't a plain `X.Y.Z` higher than the one on `main`. Comparing against the latest tag comes with the release workflow. |
| **Schema compiles** | AJV can't compile the schema (`ajv-errors`, `--all-errors`, `--strict=false`) |
| **Sample** | `sample/now.yaml` doesn't validate against the schema, or its `schema_version` isn't `v<package version>`. Nothing else keeps these in sync. |
| **Package contents** | `npm pack --dry-run` fails |

The workflow also comments on the PR with what merging will release (old
version → new version, package name, tag). The comment is updated on each push.

The checks go through every kind before failing, so one run reports every
problem. `PR Ready` is the single check to require on `main`: it passes when
the title check and the release check pass (the release check is skipped when
only the PR title is edited, which counts as passing).

### Check a schema locally

```
nvm use
npm ci
npx ajv compile -s schema/component/OmdComponent.json -c ajv-errors --all-errors --strict=false
npx ajv validate -s schema/component/OmdComponent.json -d schema/component/sample/now.yaml -c ajv-errors --all-errors --strict=false
(cd schema/component && npm pack --dry-run)
```

## Installing

The `@wbd` scope is served by JFrog Artifactory. Point npm at it in `~/.npmrc`
(or the consuming repo's `.npmrc`):

```
@wbd:registry=https://discovery.jfrog.io/artifactory/api/npm/wbd-npm/
//discovery.jfrog.io/artifactory/api/npm/wbd-npm/:_authToken=<JFrog identity token>
```

Get an identity token at <https://discovery.jfrog.io> (profile, "Generate an
Identity Token"). Personal tokens are read-only, which is all consuming needs.
Several versions side by side use aliases:

```json
"omd-schema-component-v<version>": "npm:@wbd/omd-schema-component@<version>"
```

