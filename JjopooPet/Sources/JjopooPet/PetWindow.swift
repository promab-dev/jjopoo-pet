import AppKit

/// 无边框、透明背景、永远置顶的宠物窗口。
final class PetWindow: NSWindow {

    override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(
            contentRect: contentRect,
            styleMask: style,
            backing: backingStoreType,
            defer: flag
        )

        // --- 透明背景 ---
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false

        // --- 永远置顶 ---
        // .statusBar 这一层在普通窗口和全屏应用之上，但不会盖住系统菜单。
        // 如果想更靠上可以用 .screenSaver，想低一点可以用 .floating。
        level = .statusBar

        // 在所有 Space 都显示，并且不影响 Mission Control / 全屏切换
        collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .fullScreenAuxiliary,
            .ignoresCycle
        ]

        // 无边框窗口默认不能成为 key window，这里先保持默认行为，
        // 之后要做点击交互时再放开（见下方 canBecomeKey）。
        ignoresMouseEvents = false

        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
    }

    // 无边框窗口需要显式允许，否则收不到键盘/点击焦点。
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// 右键菜单的内容由 AppDelegate 提供（需要读当前姿势状态）。
    var menuProvider: (() -> NSMenu)?

    // 在窗口层面拦右键，比在 view 里实现更可靠：
    // 无边框窗口的 rightMouseDown 有时不会传到 contentView。
    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menuProvider?() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: contentView ?? self.contentView!)
    }
}
