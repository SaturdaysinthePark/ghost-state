# Contributing to Ghost State

Thanks for helping. Ghost State is early; the roadmap is in [docs/ROADMAP.md](docs/ROADMAP.md).

## Ground rules

- Every change keeps `swift build` warning-free under Swift 6 strict concurrency and keeps
  `swift run GhostCoreChecks` passing.
- New behaviour comes with a check in `Tests/GhostCoreChecks`. Prove the check can fail before
  relying on it.
- Anything that signals, stops or deletes must only act on things Ghost State itself started or
  found, identified by id (never a path or pid supplied by a client).
- Engine adapters must be testable against a fake engine; do not require a real model in checks.

## Layout

```
Sources/GhostCore/       Core library: registry, metadata, engines, supervisor, jobs, history
Sources/ghoststated/     Background helper (owns the engines, serves the local API)
Sources/ghoststate/      Command line tool
Sources/GhostStateApp/   The Mac app (SwiftUI)
Tests/GhostCoreChecks/   Checks (a small self-contained runner)
Tests/FakeEngine/        A fake inference engine the checks launch instead of real models
scripts/                 App bundle and icon builders
docs/                    Roadmap and README assets
```

Build with Xcode 16 or later (`swift build`, `scripts/check.sh` for every check, `scripts/build-app.sh`).

## Licence

By contributing you agree that your contributions are licensed under the Apache License 2.0.
