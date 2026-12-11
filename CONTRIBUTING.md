# Contributing to macshot

Thanks for your interest in contributing! macshot is open to bug fixes, improvements, and new features.

## Before you start

- **Bug fixes:** Open a PR directly with a clear description of what's broken and how you fixed it.
- **New features / large changes:** Open an issue first to discuss the approach. This avoids wasted effort if the feature doesn't fit the project direction.
- **Small improvements** (UI polish, performance, code cleanup): PRs welcome without prior discussion.

## Development setup

1. Open `macshot.xcodeproj` in Xcode
2. Build & Run (Cmd+R)
3. Grant Screen Recording permission when prompted

The project uses synchronized file groups — just create `.swift` files in `macshot/` and Xcode picks them up.

## Tests

```
scripts/run-tests.sh                      # everything
scripts/run-tests.sh AnnotationGeometryTests          # one class
scripts/run-tests.sh AnnotationGeometryTests/testMoveIsReversible   # one test
```

The `macshotTests` target compiles the app sources directly instead of using a
host app, so tests run headless — no Screen Recording permission, no windows.
Add `.swift` files to `macshotTests/` and Xcode picks them up.

What belongs in a test: anything that is a function of its inputs — coordinate
maths, hit testing, encoding and decoding, filename templates, shortcut
matching, the pixel comparisons behind scroll capture. AppKit types are fine
(`NSImage`, `NSEvent`, `NSColor` all work headless); building fixtures with
`ImageProbe.makeImage` keeps pixels identical on Retina and in CI.

What doesn't: anything needing real screen capture, a window server session, or
the network. Where that logic matters, extract the computation — see
`ScrollFrameAnalyzer` (pixel maths split out of the capture session) and
`RecordingEngine.cropRect(for:displayBounds:)`.

`macshotTests/TestSupport.swift` has the shared helpers: `withDefaults` for
isolated UserDefaults, `ImageProbe` for deterministic images and pixel probes,
`TestKeyEvent` for synthesized key events, and `Reflect`/`FieldDescriber` for
comparing every stored property of a value at once.

## Guidelines

- **Pure AppKit.** No SwiftUI (except `BeautifyRenderer` which requires it for mesh gradients). No Electron, no web views.
- **No new dependencies** unless absolutely necessary. Prefer Apple frameworks.
- **Minimum target is macOS 12.3.** Use `@available` guards for newer APIs.
- **Test on single and multi-monitor setups** if your change touches coordinates, overlays, or screen capture.
- **Don't add features to the PR beyond what it claims to fix/add.** Keep PRs focused.
- **Match existing code style.** No SwiftLint, no formatter — just follow what's already there.

## PR checklist

- [ ] Builds without warnings
- [ ] `scripts/run-tests.sh` passes, with tests for any logic you added
- [ ] Tested manually in the real app
- [ ] Doesn't break existing behavior
- [ ] Commit message describes *what* and *why*

## 发布本项目的更新

1. 构建 Release 版，保持应用的 Bundle ID 和 Sparkle 公钥一致。每次发布都递增构建号（`CURRENT_PROJECT_VERSION`）。最低系统版本和构建号会从 DMG 内的应用读取。
2. 将新的 DMG 和当前 `appcast.xml` 放入单独的发布暂存目录。用 Sparkle 的 `generate_appcast` 签名并更新列表。以下示例使用本机钥匙串中的 `mrlihx/macshot` 签名密钥，将标签替换为本次实际版本。

   ```sh
   generate_appcast --account mrlihx/macshot --maximum-deltas 0 \
     --download-url-prefix "https://github.com/mrlihx/macshot/releases/download/v4.5.1/" \
     ./release-staging
   ```

3. 将生成更新列表时使用的同一个 DMG 上传到对应的 GitHub Release，再将生成的 `appcast.xml` 提交到本仓库的 `main` 分支。若发布测试版，生成列表时加上 `--channel beta`，并在 GitHub 上标记为预发行版。

Sparkle 签名用于验证更新文件。私钥保存在发布者的 macOS 钥匙串中，仓库只包含公钥。请使用同一密钥发布后续版本。

## Questions?

Open an issue or start a discussion.
