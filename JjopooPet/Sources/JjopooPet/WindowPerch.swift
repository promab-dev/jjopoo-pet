import AppKit
import ApplicationServices

/// 盯着最前面的普通窗口，把它的位置持续报给外面——
/// 「站在窗口顶上」功能的眼睛。
///
/// 用辅助功能 API（AXUIElement）读最前应用的焦点窗口坐标，需要用户在
/// 系统设置 → 隐私与安全性 → 辅助功能 里授权。没授权时 `isTrusted`
/// 为 false，`requestTrust()` 会弹系统授权引导。
///
/// **注意：本 app 是临时签名（codesign --sign -），每次重新构建签名都
/// 会变，授权会失效需要重新勾选。** 日常使用（不重新构建）不受影响。
final class WindowPerch {

    /// 每次轮询的结果：最前窗口的 frame（AppKit 坐标，左下原点），
    /// 没有合适的窗口时为 nil。
    var onTarget: ((NSRect?) -> Void)?

    private var timer: Timer?

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// 弹出系统的辅助功能授权引导。返回当前是否已授权
    /// （第一次调用时必然是 false——用户还没来得及去设置里勾选）。
    @discardableResult
    static func requestTrust() -> Bool {
        let opts = [
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
        ] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    func start() {
        guard timer == nil else { return }
        // 0.5s 一次：跟手感和 CPU 的折中。拖窗口时宠物略有延迟地跟上，
        // 反而像活物追着跑，不是钉死在窗口上的贴纸。
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.onTarget?(self.frontmostWindowFrame())
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// 最前应用的焦点窗口 frame。过滤掉自己和小浮窗（调色板、tooltip 等）。
    private func frontmostWindowFrame() -> NSRect? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return nil }

        let ax = AXUIElementCreateApplication(app.processIdentifier)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
                  ax, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let win = winRef, CFGetTypeID(win) == AXUIElementGetTypeID()
        else { return nil }
        let winEl = win as! AXUIElement

        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
                  winEl, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(
                  winEl, kAXSizeAttribute as CFString, &sizeRef) == .success
        else { return nil }

        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        else { return nil }

        // 太小的不算「可以站的窗口」
        guard size.width > 200, size.height > 120 else { return nil }

        // AX 给的是 CG 坐标（主屏左上原点、y 向下），换算成 AppKit
        // （主屏左下原点、y 向上）。只换 y，x 两边一致。
        guard let primary = NSScreen.screens.first else { return nil }
        let appkitY = primary.frame.maxY - pos.y - size.height
        return NSRect(x: pos.x, y: appkitY, width: size.width, height: size.height)
    }
}
