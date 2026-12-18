# Contributing to Tocsin

Thanks for your interest. Bug reports, rule suggestions, new test cases and pull requests are welcome.

## Before you start

- Read [docs/SPEC.md](docs/SPEC.md), the design reference, and [docs/plan.md](docs/plan.md).
- For anything larger than a small fix, open an issue first so we can agree on the approach.
- Working with an AI coding agent? Give it [docs/AGENTS.md](docs/AGENTS.md): the architecture, the invariants and the recipes, in one document.
- Rule changes are the most useful contributions. A rule change must come with test cases in `Tests/corpus/`. The rules file format is described in [docs/rules-format.md](docs/rules-format.md).

## Building and testing

Requirements: macOS 14 or later and the Xcode Command Line Tools. Xcode is not needed.

```sh
make build   # build everything
make test    # unit tests and the JSON test corpus
make bench   # time script inspection and the hook in a release build (needs python3)
make app     # assemble build/Tocsin.app (ad hoc signed)
make icon    # draw Resources/AppIcon.icns again (needs python3)
swift build --product Tocsin && .build/debug/Tocsin --snapshot-banners /tmp/banners.png [--en|--fr] [--dark]
             # draw sample banners into an image, to work on their look (debug builds only);
             # --snapshot-main and --snapshot-onboarding draw the main window and the welcome screen
```

Tests use Swift Testing. In test files, write `@testable import TocsinTestSupport` instead of `import Foundation`. With the Command Line Tools alone, a direct `import Foundation` next to `import Testing` fails to compile, because the CLT do not ship the `_Testing_Foundation` module (see `Tests/TocsinTestSupport/TestSupport.swift`).

The default data in `Data/` is compiled into `TocsinCore` through `Sources/TocsinCore/Generated/EmbeddedData.swift`. `make build` and `make test` regenerate it. If you build with `swift build` directly after editing `Data/`, run `make embed` first and commit both files. A test fails when they differ.

The classifier is tested against a language-agnostic corpus in `Tests/corpus/`. Each case gives a command or tool call, the files and symlinks that exist, the environment and the expected level and rule ids; [Tests/corpus/README.md](Tests/corpus/README.md) describes the format. If you fix a misclassification, add the case that shows it.

## Code style

- Everything in the repository is written in American English: code, comments, docs and commit messages. The only exceptions are `README.fr.md` and the French localization files.
- Comments are short and human: a few words before a block or at the end of a line. No decorative separators such as `// ====` or `# ----`.
- Each function gets a doc comment of one or two sentences, without parameter or return sections.
- All function signatures use explicit types.
- `TocsinCore` must stay platform-neutral: Foundation only, no AppKit or SwiftUI. Rules and language patterns are data in `Data/`, not code.
- Python is only for helper scripts: Python 3.12+, type annotations, and the same docstring style.
- Commit messages follow [Conventional Commits](https://www.conventionalcommits.org/) (`feat:`, `fix:`, `docs:`, `test:`, `refactor:`, `chore:`).

## Privacy and safety

Tocsin must never access the network at runtime or collect telemetry. Pull requests that add either will not be accepted. The hook must never crash or hang Claude Code: when something fails, it answers `ask`, never a silent allow.

## License of contributions

Tocsin is distributed under the [PolyForm Noncommercial License 1.0.0](LICENSE).

By contributing, you agree that the author may also distribute your contribution under other licenses, including commercial ones.
