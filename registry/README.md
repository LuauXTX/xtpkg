# Registry template

This is an empty custom-registry template. XTPKG's default public registry is
https://github.com/LuauXTX/xtpkg-registry. Copy this template
into a dedicated GitHub repository, enable branch protection and required PR
review, and configure XTPKG with its raw HTTPS base URL or a local directory.

Keep `index.json` as a discovery map. Store package records under
`packages/<scope>/<name>.json` (or `packages/<name>.json` for unscoped packages).
Use `xtpkg publish` in a package repository to generate an immutable version
record. Merge the new version into the existing record, preserving all old
versions, and update the index's metadata path/description.

New packages and versions require a pull request. Maintainers review identity,
repository ownership, license, source code, dependency declarations, entrypoint,
commit availability, and checksum. Merge approval makes metadata visible to
clients. A Git commit/checksum identifies bytes; it does not certify their safety.
Do not approve native capabilities or mutable tag-only versions.

Validate a candidate registry with:

```text
luauxtx tools/validate-registry.luau path/to/candidate [path/to/previous]
```

Run the validator from the XTPKG checkout, with LuauXTX and Git installed. The
optional previous snapshot enforces that existing packages and versions remain
present and unchanged. CI should provide the base branch registry as `previous`
and require this check before merging. Do not use a PR's own modified validator
as a trusted approval gate. The validator is read-only and does not fetch code.

Local test registries can use absolute paths to Git fixture repositories with
`--allow-local-sources`; production metadata must use public HTTPS Git URLs.
No write API or GitHub authentication is required by XTPKG for public installs.

## Cross-registry versions

Use `xtpkg registry add team https://example.org/registry` to name an index,
then `xtpkg publish --registry team` to prepare a submission for review.
The command only creates local JSON. Follow the selected maintainer's PR
instructions. The index stays at `registry_version = 1`. Index keys and
package names stay unqualified. Each immutable version may add a
`registries` object alongside its `dependencies`.

For example, a package published to `team` could have these declarations
in its committed `xtpkg.toml`.

```toml
[registries]
helpers = "https://example.org/helpers"

[dependencies]
core = "^1.0.0"
"helpers:vendor/codec" = "~2.3.0"
"official:pretty" = "*"
```

The corresponding fields inside the version record are shown below.
Keep the generated source URL, exact Git revision, entrypoint and checksum
in the complete submission.

```json
{
  "registries": {
    "helpers": "https://example.org/helpers"
  },
  "dependencies": {
    "core": "^1.0.0",
    "helpers:vendor/codec": "~2.3.0",
    "official:pretty": "*"
  }
}
```

Here `core` resolves in `team`. The declaring package's mapping determines
the origin of `vendor/codec`, even if a consuming project defines `helpers`
differently. The built-in `official` alias always selects LuauXTX. Unqualified
dependencies of published packages always inherit their parent registry.
When publishing to another registry, qualify dependencies that must stay at
their original source. Use HTTPS mappings for distributed packages.
Remote indexes cannot redirect dependencies to local paths or Git fixtures.

The registry validator checks alias syntax, version ranges, mapping types
and immutability. Reviewers should check the new version's mappings against
the committed manifest and confirm that the referenced registries are trusted.
The installer verifies the snapshot's manifest against the version record.
A different URL or dependency declaration requires a new version. Keep
approved mappings in the version record when merging a submission. Older
records without qualified dependencies need no changes.
