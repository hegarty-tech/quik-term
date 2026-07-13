# Third-party licenses

QuikTerm is MIT-licensed (see [LICENSE](LICENSE)). It builds on the
following third-party software:

## Ghostty (libghostty)

- **What**: the embedded terminal engine — vendored as a git submodule
  at `vendor/ghostty` and compiled into `GhosttyKit.xcframework`.
- **License**: MIT — Copyright (c) 2024 Mitchell Hashimoto, Ghostty
  contributors. Full text: `vendor/ghostty/LICENSE`.
- **Home**: <https://github.com/ghostty-org/ghostty>

Ghostty bundles its own third-party components (fonts, zig libraries,
terminfo, …); see the Ghostty repository for their licenses.

## TOMLKit

- **What**: TOML parsing/serialization for the QuikTerm config file —
  fetched by Swift Package Manager (see `Package.swift`).
- **License**: MIT — Copyright (c) 2024 Jeff Lebrun.
- **Home**: <https://github.com/LebJe/TOMLKit>

## toml++ (tomlplusplus)

- **What**: the C++ TOML engine bundled inside TOMLKit (its `CTOML`
  target).
- **License**: MIT — Copyright (c) Mark Gillard.
- **Home**: <https://github.com/marzer/tomlplusplus>
