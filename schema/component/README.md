# @wbd/omd-schema-component

JSON schema (draft-07) for OMD component `now.yaml` files. The package version
is the schema version.

> The schema is an empty placeholder (version `0.0.0`) until the existing
> versions are backfilled.

- `OmdComponent.json`: the schema (`main`). The real schema uses ajv-errors keywords,
  so compile it with AJV `strict: false` and the ajv-errors plugin.
- `sample/now.yaml`: an example `now.yaml` that validates against the schema.
  Its `schema_version` is `v` plus the package version.

## Install

The `@wbd` scope is served by JFrog Artifactory. See the
[repository README](../../README.md#installing) for the `.npmrc` setup.

```
npm install @wbd/omd-schema-component@<version>
```

To use several versions side by side, install them with aliases:

```json
"omd-schema-component-v<version>": "npm:@wbd/omd-schema-component@<version>"
```

Release notes: [GitHub releases](https://github.com/wbd-streaming/omd-schema/releases)
(tags `component-vX.Y.Z`).
