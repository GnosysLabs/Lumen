# Plan: Lumen's own name everywhere

Status (15 December 2026): done.

Lumen is its own product, built from an MIT-licensed open-source project.
Everything now carries Lumen's name:

- App: `Lumen.app`, bundle ID `com.gnosyslabs.lumen`, Keychain service
  `com.gnosyslabs.lumen`, folders `~/Library/Application Support/Lumen`,
  `~/Library/Logs/Lumen`, `~/.lumen`, `~/.config/lumen`, settings variables
  `LUMEN_*`, config file `lumen.toml`.
- Code: Python package `lumen` (installed as `lumen-agent`, because `lumen`
  is taken on PyPI), command `lumen`, Swift modules `LumenCore`,
  `LumenClient`, `LumenApp`, tool `lumen-client`, Rust crates `lumen-*`.
- Repo, releases, updates, install script and website: GnosysLabs/Lumen,
  `gnosyslabs.github.io/Lumen`, `Lumen-macOS.dmg`, `lumen-update.json`.
- Images: README, website, favicon, link preview and Linux icon are Lumen's.

## What still says the old name, on purpose
- `LICENSE`: the original copyright line. MIT requires keeping it.

Lumen does not import anything from Freefall (user's decision, 15 December
2026): no settings, keys or folders are carried over.

## Still open
- Update signing: `src/lumen/update_keys.json` is empty, so in-app updates are
  refused until Lumen has its own Ed25519 release key (private key kept off
  GitHub).
- GitHub Pages must be turned on for GnosysLabs/Lumen (folder `docs`) before
  the install command in the README works.
- The website's comparison pages were written for the original project and
  could be rewritten in Lumen's voice.
