# Contributing

Use macOS with Xcode command line tools, Swift 6 and LuaJIT. Run these checks from the repository root.

```bash
luajit tests/agent_list.lua
luajit tests/init.lua
./hud/build.sh --universal
./tests/bundle.sh
```

There is no CI; run these checks locally before opening a pull request. The Lua tests use a mock Rex API. The bundle check verifies the signature, both CPU architectures, the HUD page and the license files. Open `hud/index.html` in a browser to preview the UI with sample data.

Describe the behavior you changed and the checks you ran in your pull request. For UI changes, use sample data in screenshots. Report vulnerabilities [privately](SECURITY.md).

## Publishing a release

Releases are built, signed and notarized on the maintainer's Mac. You need the Developer ID Application certificate in the login keychain, an App Store Connect API key in `.env` (copy `.env.example`), `luajit` and the `gh` CLI.

Push the intended commit to `main`, then run this with the next version number.

```bash
scripts/release.sh 1.2.3 --dry-run   # build, sign, notarize and verify only
scripts/release.sh 1.2.3             # also tag v1.2.3 and publish the GitHub Release
```

The script runs the tests and builds the universal app. It signs it with the hardened runtime, notarizes and staples it, and checks it passes Gatekeeper. Then it pushes the `v1.2.3` tag and uploads a ZIP and SHA-256 checksum to GitHub Releases. A full release refuses to run unless the tree is clean, `HEAD` equals `origin/main` and the tag is new.
