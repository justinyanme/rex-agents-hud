# Contributing

Use macOS with Xcode command line tools, Swift 6 and LuaJIT. Run these checks from the repository root.

```bash
luajit tests/agent_list.lua
luajit tests/init.lua
./hud/build.sh --universal
./tests/bundle.sh
```

The Lua tests use a mock Rex API. The bundle check verifies the signature, both CPU architectures, the HUD page and the license files. Open `hud/index.html` in a browser to preview the UI with sample data.

Describe the behavior you changed and the checks you ran in your pull request. For UI changes, use sample data in screenshots. Report vulnerabilities [privately](SECURITY.md).

## Publishing a release

After CI passes on the intended main commit, an administrator can push a new stable version tag. Replace the example version with the next release number.

```bash
git tag v1.2.3
git push origin v1.2.3
```

The release workflow accepts only `vMAJOR.MINOR.PATCH` tags. It builds and verifies the universal app, then publishes a ZIP and SHA-256 checksum on GitHub Releases. Download both files and verify the archive using the instructions in the README.
