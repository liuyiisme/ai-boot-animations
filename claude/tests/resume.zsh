#!/bin/zsh
# 用法：zsh claude/tests/resume.zsh [项目目录] [四合一应用键]，不传参数测 Claude。
# 在独立的测试 App 里跑真实窗口和播放器，隔离配置、偏好和日志。需登录 macOS 图形桌面。
set -euo pipefail
tests=${0:A:h}
cd "${1:-$tests/..}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
contents="$tmp/ResumeCheck.app/Contents"
assets="$PWD/assets"
resources="$contents/Resources"
flags=()
case ${PWD:t} in
  claude) key=claude; flags=(-DCLAUDE) ;;
  codex) key=gpt ;;
  deepseek|antigravity) key=${PWD:t} ;;
  mac-all-in-one)
    flags=(-DALL_IN_ONE)
    key=${2:-claude}
    resources="$resources/${key/gemini/antigravity}"
    assetKey=${key/gemini/antigravity}
    assets="$PWD/../${assetKey/gpt/codex}/assets" ;;
  *) exit 2 ;;
esac
case $key in
  claude) bundle=com.anthropic.claudefordesktop ;;
  gpt) bundle=com.openai.codex ;;
  antigravity) bundle=com.google.antigravity ;;
  gemini) bundle=com.google.GeminiMacOS ;;
  deepseek) bundle=com.deepseek.dsh ;;
  *) exit 2 ;;
esac
mkdir -p "$contents/MacOS" "$resources" "$tmp/Library/Logs"
for video in intro loop; do ln -s "$assets/$video.mp4" "$resources/$video.mp4"; done
cat > "$contents/Info.plist" <<'PLIST'
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.tests.ClaudeResumeCheck</string>
<key>CFBundleExecutable</key><string>ResumeCheck</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
sed -e '/^let app = NSApplication.shared/,$d' \
    -e "s/\"${bundle//./\\.}\"/\"local.tests.ClaudeResumeCheck\"/g" \
    -e 's/FileManager.default.homeDirectoryForCurrentUser/Bundle.main.bundleURL.deletingLastPathComponent()/g' \
    Sources/main.swift > "$tmp/main.swift"
cat "$tests/ResumeChecks.swift" >> "$tmp/main.swift"
swiftc -suppress-warnings "${flags[@]}" "$tmp/main.swift" Sources/Media*.swift(N) -o "$contents/MacOS/ResumeCheck"
"$contents/MacOS/ResumeCheck" --repeats 2
