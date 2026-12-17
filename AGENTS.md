# MessEarthKit Guidance

MessEarthKit is a standalone Swift package. The public library lives in
`Sources/MessEarthKit`, its tests in `Tests/MessEarthKitTests` and the
command-line integration probe in `Tools/IntegrationProbe`.

## Documentation and Audience

- Write for readers encountering MessEarthKit independently. Explain the Swift
  package without assuming knowledge of other repositories or a workspace.
- Keep setup, API examples, format contracts, limitations and contributor
  instructions self-contained. Required links and tools must be available from
  a standalone checkout or a documented public dependency.
- Describe capabilities directly. Mention a consuming application only when
  documenting a specific integration; explain any context that reader needs.
- Keep the README focused on getting started. Put detailed current contracts in
  [`docs/TECHNICAL_REFERENCE.md`](docs/TECHNICAL_REFERENCE.md),
  [`docs/GLB_INFO.md`](docs/GLB_INFO.md) and
  [`docs/NATIVE_PREPARATION.md`](docs/NATIVE_PREPARATION.md).
- Keep internal implementation plans, task handoffs, machine/account history and
  workspace-specific verification logs in separate maintainer documentation.
  Do not create `docs/internal/` here. When working in an integration workspace,
  use its maintainer documentation index; that checkout must remain optional for
  outside contributors.
- Keep fixture provenance and license notices beside the assets they describe.
  Update current technical contracts when behavior changes; historical plans do
  not override source, tests or the current task's authorization.

## Implementation and Verification

- The package owns geographic transforms, tileset decoding, immutable capture
  assets, and explicitly selected output codecs. MessGLBKit owns shared GLB
  decoding and validation. Keep one public library module. Do not import
  SwiftUI or application types or use sibling package paths.
- Hosts supply authorized URLs and own presentation, security scopes, job
  lifetime and GPU resources. Keep package operations bounded to their assigned
  destinations and retain bounded artifact and SQLite I/O on SDK workers.
- Each mutable service has explicit isolation. Package work remains off the main
  actor. Return Sendable values; native decoder objects never escape their worker.
- Preserve raw source assets and metadata. Reject unsupported/corrupt content
  explicitly; do not supply placeholder geometry or silently change materials.
- Preserve appearance by default. Filtering/lighting approximations require an
  explicit optimized-copy profile; retain that policy through save/export/import.
- Combined standalone delivery uses GLB or standard USDZ. USDZ simplification and
  texture resizing require the explicit optimized delivery profile.
  Local coordinates use meters, East +X, Up +Y, North -Z. Use double precision
  through geographic origin subtraction.
- Use cohesive feature files, explicit mutations, descriptive names, and no
  extensions of repository-owned types. Avoid generic provider abstractions and
  public protocols before a real client needs them.
- Keep runtime diagnostics free of source credentials and private paths.
- Preserve existing user work. Do not stage, commit, push, switch branches, or
  change other repositories unless requested for that work.
- Use the repository's [`.swiftformat`](.swiftformat) when linting changed Swift
  files. Formatting is a commit-time concern; do not enable extra rules or run
  broad formatting passes.
- Run focused package tests for code changes. Verify the integration probe
  for changes to public workflows or its bundled fixtures.
  Normal tests use local fixtures and no network/API key. Add assertions only for
  distinct format, placement, material, or lifecycle risks. Do not build for docs.
- Keep SwiftPM output outside the checkout. For a standalone checkout, use
  `$HOME/Library/Developer/Xcode/DerivedData/MessEarthKit/swiftpm` as the stable
  scratch path. In an integration workspace, follow its existing build-output
  location and environment overrides.
- For substantial integration work, update its separate maintainer handoff
  before implementation or expensive builds. Finish or checkpoint one bounded
  milestone before beginning the next. Standalone contributions require no
  external handoff or private documentation checkout.
