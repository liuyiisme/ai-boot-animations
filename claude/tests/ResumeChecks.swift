// 与被测源码拼成测试程序。只跟随测试程序自己的窗口。
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()
let target = NSRunningApplication.current
let activation = Notification(name: NSWorkspace.didActivateApplicationNotification,
                              userInfo: [NSWorkspace.applicationUserInfoKey: target])
let wake = Notification(name: NSWorkspace.didWakeNotification)
var count = 0
func check(_ ok: Bool, _ label: String) {
    if !ok { print("FAIL: \(label)"); exit(1) }
    count += 1
}
func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
#if ALL_IN_ONE
let firstApp = AppDelegate(), nextApp = AppDelegate()
var delegate = firstApp
func fixture(_ owner: AppDelegate) -> Controller {
    owner.controllers = Profile.all.map { Controller($0, app: owner) }
    return owner.controller(for: target.bundleIdentifier)!
}
let first = fixture(firstApp)
let sessionKey = first.session.key
check(Set(firstApp.controllers.map { $0.session.key }).count == 5, "independent session keys")
#else
let first = AppDelegate()
#if CLAUDE
let sessionKey = "activeClaudeLoop"
check(target.bundleIdentifier == claudeBundleID, "fixture identity")
#else
let sessionKey = "activeLoopSession"
check(target.bundleIdentifier == targetBundleID, "fixture identity")
#endif
#endif
check(Config.dir.path.hasPrefix(Bundle.main.bundleURL.deletingLastPathComponent().path), "isolated settings")
first.session.clear()
first.reconnect(nil)
check(first.waiting == nil, "no playback on fresh install")
let window = NSWindow(contentRect: NSRect(x: 8, y: 18, width: 320, height: 220),
                      styleMask: .borderless, backing: .buffered, defer: false)
window.ignoresMouseEvents = true
window.alphaValue = 0.02
first.config.residualAlpha = 0.01
first.config.playIntro = false
#if ALL_IN_ONE
first.config.save(first.p.key)
firstApp.appLaunched(activation)
#else
first.config.save()
first.appLaunched(activation)
#endif
spin(0.2)
check(first.waiting != nil && first.show == nil, "wait for delayed main window")
window.orderFrontRegardless()
spin(0.9)
check(first.show?.phase == .revealed && first.show?.player.rate == 1, "start loop")
let previous = first.show
#if ALL_IN_ONE
firstApp.reconnect(wake)
#else
first.reconnect(wake)
#endif
check(first.waiting == nil && first.show === previous, "duplicate wake")
window.orderOut(nil)
spin(0.3)
check(first.show === previous && first.show?.phase == .revealed, "temporarily invisible")
window.orderFrontRegardless()
spin(0.5)
check(first.show?.overlay.isVisible == true, "return to visible window")
first.togglePause()
check(first.show?.paused == true && first.session.pauseState(for: target) == true, "pause")
first.show?.teardown()
#if ALL_IN_ONE
delegate = nextApp
let next = fixture(nextApp)
let other = nextApp.controllers.first { $0 !== next }!
other.session.clear()
check(next.session.pauseState(for: target) == true, "closing another profile preserves pause")
func notify(_ note: Notification) { nextApp.reconnect(note) }
#else
let next = AppDelegate()
func notify(_ note: Notification) { next.reconnect(note) }
#endif
next.config.playIntro = true
next.config.residualAlpha = 0.01
next.reconnect(nil)
let waiting = next.waiting
notify(activation)
check(waiting != nil && next.waiting === waiting, "one restart pending")
spin(1)
check(next.show?.paused == true && next.show?.player.rate == 0, "stay paused after helper restart")
check(next.show?.withIntro == false && next.show?.playerView.playerLayer.isReadyForDisplay == true, "paused loop first frame")
next.togglePause()
check(next.show?.player.rate == 1, "resume")
next.show?.teardown()
notify(activation)
spin(0.8)
check(next.show?.phase == .revealed && next.show?.withIntro == false, "restore on activation without intro")
next.toggleLoopNow()
spin(0.7)
notify(wake)
notify(activation)
check(next.show == nil && next.waiting == nil && next.config.loopBackground, "manual close wins")
next.previewLoop()
spin(0.4)
check(next.show != nil, "explicit reopen")
next.show?.teardown()
notify(wake)
check(next.waiting != nil, "wake schedules recovery")
next.stopShow()
spin(0.3)
check(next.waiting == nil && next.show == nil, "stop cancels recovery")
next.session.remember(target)
next.config.loopBackground = false
notify(wake)
check(next.waiting == nil, "disabled preference")
next.config.loopBackground = true
UserDefaults.standard.set(["pid": Int(target.processIdentifier), "launch": Date.distantPast, "paused": false], forKey: sessionKey)
notify(activation)
check(next.waiting == nil, "no PID reuse")
next.session.clear()
window.orderOut(nil)
print("\(count) passed")
