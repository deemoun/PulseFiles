# AGENTS.md - PulseFiles Contributor Guide

## Scope and precedence

These repository-root instructions apply to every file in PulseFiles unless a
deeper `AGENTS.md` provides more specific instructions for its subtree. Direct
user and system instructions always take precedence over any `AGENTS.md`.

## Project identity

PulseFiles is a native macOS 13+ AppKit file manager built with Swift Package
Manager. Preserve its fast, keyboard-first, independently navigable dual panes.
Do not introduce a SwiftUI rewrite unless explicitly requested. Release builds
behave as a normal file manager; DEBUG builds may opt into a cautious
experimental sandbox. Keep models, services, controllers/views, commands, and
utilities separated. See [DOCUMENTATION.md](DOCUMENTATION.md) for the detailed
architecture and maintenance guide.

## Repository map

- `Package.swift` declares the `PulseFiles` executable and five SwiftPM test
  targets: `PulseFilesCoreTests`, `PulseFilesWorkflowsTests`,
  `PulseFilesServicesTests`, `PulseFilesTests`, and `PulseFilesAppKitUITests`.
- `PulseFiles/App`, `FilePane`, `Sidebar`, and `Terminal` contain AppKit lifecycle,
  window composition, pane browsing, secondary navigation, and the opt-in terminal.
- `PulseFiles/Commands`, `Models`, `Services`, and `Utilities` contain command
  routing, value types, filesystem/persistence services, and shared helpers.
- `PulseFiles/Settings` contains preferences UI; `PulseFiles/Debug` contains
  DEBUG-oriented diagnostics UI; `PulseFiles/Resources` contains packaged assets.
- `PulseFilesCoreTests` contains AppKit-free utility and model tests;
  `PulseFilesWorkflowsTests` contains AppKit-free command-routing and workflow
  tests;
  `PulseFilesServicesTests` covers filesystem, access-policy, and persistence
  services; and `PulseFilesTests` covers application and cross-layer integration
  behavior. `PulseFilesTests/TestSupport` documents shared test-support conventions.
- `PulseFilesAppKitUITests` contains in-process AppKit wiring and accessibility
  tests.
- `qa` contains the destructive-operation matrix, evidence templates, and the
  [QA harness documentation](qa/ui-harness/README.md); `docs` contains focused
  product and engineering decisions.
- `scripts` contains build, automation, versioning, and release-validation tools.
- `RELEASE_CHECKLIST.md`, `RELEASE_NOTES.md`, and `release/VERSION` are the release
  checklist, release notes, and canonical version metadata. Follow
  [RELEASE_CHECKLIST.md](RELEASE_CHECKLIST.md) rather than duplicating release
  procedures here.

## Before editing

- Inspect the working tree with `git status --short` and review relevant diffs
  before changing files.
- Treat existing modifications as user work: do not overwrite, reformat, stage,
  revert, or otherwise touch unrelated changes.
- Never commit generated `.build/` or `artifacts/` content.
- Read the nearby implementation, tests, and any deeper `AGENTS.md` before editing.

## Verification matrix

Run the narrowest relevant checks from the repository root, expanding coverage
for cross-cutting, runnable-app, or release changes.

| Command | Use |
| --- | --- |
| `./scripts/validate_architecture.sh` | Enforce package-layer dependency and filesystem-mutation boundaries. |
| `swift test` | Run all five SwiftPM test targets. |
| `swift test --filter PulseFilesWorkflowsTests` | Run the AppKit-free command-routing and workflow suite. |
| `./scripts/run_automation_tests.sh` | Run the disposable automated suite, including the macOS System Events mutation harness. |
| `./scripts/run_automation_tests.sh --skip-system-events` | Run the disposable Swift and in-process AppKit coverage where Accessibility automation is unavailable. |
| `./scripts/build_app.sh` | Build the local DEBUG app bundle. |
| `./scripts/build_release_app.sh` | Build the release app bundle. |
| `scripts/release_validation.sh --signed-app PATH/TO/PulseFiles.app` | Produce macOS signed-release validation evidence; requires a valid signed app and Accessibility automation. |

If the standalone Command Line Tools cannot resolve XCTest, run all five targets with
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test`.
This selects full Xcode for that command only.

The package uses Swift tools 5.9. Build scripts use isolated SwiftPM paths under
`.build` and emit bundles under `artifacts`; neither directory belongs in commits.

## Architecture and safety rules

- Keep cross-pane coordination in `MainWindowViewController` and single-pane
  loading, sorting, filtering, and history in `FilePaneViewModel` and its pane
  controller. Keep menus, `MainCommand`, command routing, command bar, keyboard
  handling, localization, and tests consistent when adding a command.
- Use `FileOperationService` for **all filesystem mutations**. Never mutate the
  filesystem directly from UI code. Preserve preflight validation, explicit
  replace/skip/cancel conflict handling, cancellation, progress, and partial-result
  reporting; never overwrite silently.
- Route **every external or user-provided URL** through
  `SandboxFileAccessPolicy` before browsing or mutation, in DEBUG and release.
  Never bypass the policy. Restricted DEBUG navigation and operations must remain
  within the experimental root unless access was explicitly granted.
- The integrated terminal remains experimental, opt-in, disabled and hidden by
  default, with its first-use risk warning intact.
- Persist preferences through typed `SettingsService` properties rather than raw
  scattered `UserDefaults` keys.
- Keep UI-facing view models, state changes, and callbacks on the appropriate
  `@MainActor` boundary. Keep slow filesystem operations asynchronous where the
  existing design does so.
- Use native, restrained programmatic AppKit and existing styling helpers. Provide
  accessible names, labels/tooltips, identifiers where tested, and keyboard access
  for UI controls. Do not steal standard text-input shortcuts.
- Write Swift 5.9-compatible code, prefer focused `final` types, direct imports,
  dependency injection for testable logic, and avoid unjustified force unwraps or
  new global mutable state.

## Reef compatibility

Keep the same macOS app usable on Intel and Apple Silicon. When adding a
framework or system API, check the linked release executable for both slices.
The [universal build workflow](.github/workflows/unsigned-universal.yml)
contains the architecture and known unsupported-import checks.

For a Reef runtime check, launch the packaged app in Cutefish, open two
disposable folders, switch panes with Tab, and exercise the changed workflow.
Record the Reef version, CPU architecture, and observed result. If a guest is
unavailable, report the native macOS and binary checks that actually ran.

## Folder loading and responsiveness

- Display a freshly enumerated listing as soon as it is ready. Keep optional
  cache writes and watcher setup off the path between opening a folder and
  seeing its contents. Validate a cached listing before reusing it.
- Keep the other pane usable during slow I/O. When navigation changes, discard
  late results from the old request. Exercise this with a deliberately blocked
  filesystem read or watcher registration.
- For large-folder work, measure enumeration, per-file metadata, sorting, and
  table rendering separately. Record the entry count and whether the cache was
  warm. Measure disk-backed navigation when reporting folder-opening latency.
- Run the focused regression suites with
  `swift test --filter 'FilePaneViewModelTests|DirectoryMonitorTests|DirectorySnapshotCacheTests|FileSystemOperationSchedulerTests'`.

## Completion checklist

Before handoff:

1. Review the final diff and working tree; confirm unrelated user changes and
   generated `.build`/`artifacts` output are not included.
2. Run relevant checks from the verification matrix and add or update focused
   XCTest/AppKit/automation coverage for changed behavior and safety boundaries.
3. Update relevant documentation and localized user-facing strings when behavior,
   commands, settings, safety guidance, or release procedures change.
4. For UI changes, verify accessibility labels/identifiers, keyboard behavior, and
   appropriate accessibility test or QA coverage.
5. Confirm external URLs still pass through `SandboxFileAccessPolicy`, sandbox and
   terminal safeguards remain intact, and no direct UI filesystem mutation was
   introduced outside `FileOperationService`.
6. In the handoff summary, state user-visible behavior, sandbox/terminal/destructive
   operation safety implications, the exact commands run, and every environmental
   limitation or skipped check.
