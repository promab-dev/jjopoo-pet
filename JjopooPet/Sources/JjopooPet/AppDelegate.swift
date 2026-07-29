import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {

    /// 宠物窗口的尺寸（点）。
    ///
    /// 素材单帧是 192×208 像素（不是正方形）。素材包 README 推荐显示成
    /// 96×104 点——Retina 屏上 1 点 = 2 物理像素，正好 1:1 用满素材分辨率，
    /// 最清晰。放大到 144×156（1.5 倍）也还行，再大就开始糊了。
    ///
    /// 改这个值要保持 192:208 的比例，否则宠物会被拉变形。
    // 素材作者推荐的显示尺寸（Retina 素材 192×208px 显示为 96×104pt）。
    // 保持 192:208 比例。注意：改这里之前先确认 PetView 里 imageView 的
    // 优先级压制还在，否则 Auto Layout 会把窗口撑回素材原始尺寸。
    static let petSize = NSSize(width: 96, height: 104)

    /// 窗口底边距离屏幕可见区域底部（Dock 上沿）的距离。
    static let bottomMargin: CGFloat = 0

    /// 存窗口位置的 UserDefaults key。存的是窗口左下角的绝对屏幕坐标。
    private static let savedOriginKey = "jjopoo.windowOrigin"

    // 设置项的 UserDefaults key
    private static let nightModeKey = "jjopoo.nightMode"      // 默认开
    private static let breakMinutesKey = "jjopoo.breakMinutes" // 默认 45
    private static let perchKey = "jjopoo.perch"               // 默认关（要授权）

    private var window: PetWindow!
    private var petView: PetView!

    /// 菜单栏图标。没有 Dock 图标的 app 需要一个常驻入口。
    private var statusItem: NSStatusItem!

    /// 「站在窗口上」的窗口追踪器。
    private let perch = WindowPerch()
    private var perchEnabled = false

    /// 用户拖动过之后就不再自动摆位，尊重用户放的位置。
    /// 启动时如果成功恢复了上次的位置，也算「摆过」。
    private var hasBeenMoved = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 防多开：同 bundle id 已有实例在跑就退出。用户从不同路径打开
        // （桌面解压版 / 应用程序版 / 开发版）会各起一个进程，出现
        // 两只 jjopoo 抢同一份 UserDefaults。裸可执行文件调试不受影响
        // （没有 bundle id，查询结果为空）。
        let myPid = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(
            withBundleIdentifier: Bundle.main.bundleIdentifier ?? ""
        ).filter { $0.processIdentifier != myPid }
        if !others.isEmpty {
            NSApp.terminate(nil)
            return
        }

        petView = PetView(frame: NSRect(origin: .zero, size: Self.petSize))
        petView.onDragEnd = { [weak self] in
            self?.hasBeenMoved = true
            self?.saveWindowOrigin()
        }

        window = PetWindow(
            contentRect: NSRect(origin: .zero, size: Self.petSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = petView
        window.menuProvider = { [weak self] in self?.buildMenu() ?? NSMenu() }

        // 有上次存下来的位置就用它，否则回到屏幕底部居中
        if let saved = restoredOrigin() {
            window.setFrameOrigin(saved)
            hasBeenMoved = true
        } else {
            positionAtBottomCenter()
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )

        window.orderFrontRegardless()

        // 从设置里恢复各功能开关
        let d = UserDefaults.standard
        petView.nightModeEnabled =
            d.object(forKey: Self.nightModeKey) == nil ? true : d.bool(forKey: Self.nightModeKey)
        petView.breakIntervalMinutes =
            d.object(forKey: Self.breakMinutesKey) == nil ? 45 : d.integer(forKey: Self.breakMinutesKey)

        setupStatusItem()

        // 栖息：追踪器持续汇报最前窗口位置，这边决定要不要跟过去
        perch.onTarget = { [weak self] frame in self?.followPerchTarget(frame) }
        if d.bool(forKey: Self.perchKey), WindowPerch.isTrusted {
            perchEnabled = true
            perch.start()
        }

        // 开场先打个招呼，wave 播完会自动回到 idle
        petView.play(.wave)
    }

    @objc private func screenParametersChanged() {
        // 用户手动摆过位置就别再动它
        guard !hasBeenMoved else { return }
        positionAtBottomCenter()
    }

    /// 把窗口放到主屏幕底部居中。
    /// 用 visibleFrame 而不是 frame，这样会自动避开 Dock 和菜单栏。
    private func positionAtBottomCenter() {
        guard let screen = NSScreen.main else { return }
        let visible = screen.visibleFrame
        let size = window.frame.size

        window.setFrameOrigin(
            NSPoint(
                x: visible.midX - size.width / 2,
                y: visible.minY + Self.bottomMargin
            )
        )
    }

    // MARK: - 位置持久化

    /// 记住宠物现在待的地方。拖拽结束和退出时各存一次。
    private func saveWindowOrigin() {
        guard let window else { return }
        UserDefaults.standard.set(
            NSStringFromPoint(window.frame.origin),
            forKey: Self.savedOriginKey
        )
    }

    /// 读回上次的位置。**读到了也要校验还在不在屏幕上**——
    /// 存的是绝对坐标，接过外接显示器再拔掉、或者改了分辨率之后，
    /// 那个坐标可能落在不存在的区域。宠物没有 Dock 图标，飘到屏幕外
    /// 就只能 pkill，所以宁可回退到默认位置。
    private func restoredOrigin() -> NSPoint? {
        guard let value = UserDefaults.standard.string(forKey: Self.savedOriginKey)
        else { return nil }

        // 值坏掉时 NSPointFromString 返回 (0,0)，不特判——(0,0) 是屏幕
        // 左下角，本来就是合法位置，下面的可见性校验会一并把它兜住。
        let origin = NSPointFromString(value)
        let rect = NSRect(origin: origin, size: Self.petSize)
        return isMostlyVisible(rect) ? origin : nil
    }

    /// 这个矩形是否有足够大一块落在某个屏幕的可见区域里。
    /// 要求一半面积可见——只露个角也算「看得见」，但用户其实够不着。
    private func isMostlyVisible(_ rect: NSRect) -> Bool {
        let needed = rect.width * rect.height * 0.5
        for screen in NSScreen.screens {
            let overlap = screen.visibleFrame.intersection(rect)
            if !overlap.isNull, overlap.width * overlap.height >= needed {
                return true
            }
        }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 只在用户确实摆过位置时才存。少了这个判断的话，
        // 点过「回到屏幕底部」再退出，会把刚清掉的存档又写回去，
        // 下次启动又跳回老地方（实测踩到过）。
        guard hasBeenMoved else { return }
        saveWindowOrigin()
    }

    // MARK: - 菜单栏图标

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        // 用 idle 第一帧当图标。彩色不做 template——jjopoo 就该是橙色的
        if let url = Asset.idle.frameURL(0), let img = NSImage(contentsOf: url) {
            img.size = NSSize(width: 18, height: 19.5)   // 保持 192:208
            statusItem.button?.image = img
        } else {
            statusItem.button?.title = "🦊"
        }

        let menu = NSMenu()
        menu.delegate = self   // 每次展开时刷新各项状态

        menu.addItem(makeItem("隐藏 jjopoo", #selector(toggleVisibility), tag: 1))
        menu.addItem(makeItem("回到屏幕底部", #selector(recenter)))
        menu.addItem(.separator())

        let poseItem = NSMenuItem(title: "换个动作", action: nil, keyEquivalent: "")
        poseItem.submenu = buildPoseSubmenu()
        poseItem.tag = 6
        menu.addItem(poseItem)
        menu.addItem(.separator())

        menu.addItem(makeItem("开机自启", #selector(toggleLoginItem), tag: 2))
        menu.addItem(makeItem("夜间作息（23:00–7:00 睡觉）", #selector(toggleNightMode), tag: 3))

        let breakItem = NSMenuItem(title: "休息提醒", action: nil, keyEquivalent: "")
        breakItem.tag = 4
        let breakMenu = NSMenu()
        for minutes in [0, 30, 45, 60] {
            let item = NSMenuItem(
                title: minutes == 0 ? "关闭" : "每 \(minutes) 分钟",
                action: #selector(setBreakInterval(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = minutes
            breakMenu.addItem(item)
        }
        breakItem.submenu = breakMenu
        menu.addItem(breakItem)

        menu.addItem(makeItem("站在窗口上（需辅助功能权限）", #selector(togglePerch), tag: 5))
        menu.addItem(.separator())
        menu.addItem(makeItem("退出 jjopoo", #selector(quit), key: "q"))

        statusItem.menu = menu
    }

    private func makeItem(_ title: String, _ action: Selector,
                          key: String = "", tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.tag = tag
        return item
    }

    /// 状态菜单每次展开时刷新勾选状态和动态文案。
    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items {
            switch item.tag {
            case 1:
                item.title = window.isVisible ? "隐藏 jjopoo" : "显示 jjopoo"
            case 2:
                item.state = SMAppService.mainApp.status == .enabled ? .on : .off
            case 3:
                item.state = petView.nightModeEnabled ? .on : .off
            case 4:
                for sub in item.submenu?.items ?? [] {
                    let minutes = sub.representedObject as? Int ?? -1
                    sub.state = (minutes == petView.breakIntervalMinutes) ? .on : .off
                }
            case 5:
                item.state = perchEnabled ? .on : .off
            case 6:
                item.submenu = buildPoseSubmenu()   // 勾选跟着当前常驻动作走
            default:
                break
            }
        }
    }

    @objc private func toggleVisibility() {
        if window.isVisible {
            window.orderOut(nil)
        } else {
            window.orderFrontRegardless()
        }
    }

    @objc private func toggleLoginItem() {
        let svc = SMAppService.mainApp
        do {
            if svc.status == .enabled {
                try svc.unregister()
                log("已关闭开机自启")
            } else {
                try svc.register()
                log("已设置开机自启")
            }
        } catch {
            log("⚠️ 开机自启设置失败：\(error.localizedDescription)")
        }
    }

    @objc private func toggleNightMode() {
        petView.nightModeEnabled.toggle()
        UserDefaults.standard.set(petView.nightModeEnabled, forKey: Self.nightModeKey)
        log("夜间作息：\(petView.nightModeEnabled ? "开" : "关")")
    }

    @objc private func setBreakInterval(_ sender: NSMenuItem) {
        guard let minutes = sender.representedObject as? Int else { return }
        petView.breakIntervalMinutes = minutes
        UserDefaults.standard.set(minutes, forKey: Self.breakMinutesKey)
        log("休息提醒：\(minutes == 0 ? "关" : "每 \(minutes) 分钟")")
    }

    // MARK: - 站在窗口上

    @objc private func togglePerch() {
        if perchEnabled {
            perchEnabled = false
            perch.stop()
            UserDefaults.standard.set(false, forKey: Self.perchKey)
            petView.dropToGround()   // 还悬在窗口顶上的话掉回地面
            log("站在窗口上：关")
            return
        }

        guard WindowPerch.isTrusted else {
            // 弹系统授权引导。授权是在系统设置里勾的，勾完回来再点一次
            // 这个菜单项即可生效（临时签名的 app 重新构建后要重新授权）。
            WindowPerch.requestTrust()
            log("⚠️ 需要辅助功能权限：系统设置 → 隐私与安全性 → 辅助功能里勾选 JjopooPet，然后再点一次菜单")
            return
        }

        perchEnabled = true
        perch.start()
        UserDefaults.standard.set(true, forKey: Self.perchKey)
        log("站在窗口上：开")
    }

    /// 追踪器的汇报到了：决定要不要把宠物挪到最前窗口的顶边。
    private func followPerchTarget(_ frame: NSRect?) {
        guard perchEnabled, !petView.isBusyForPerch else { return }

        guard let frame else {
            // 没有可站的窗口（全关了/只剩小浮窗）：悬空的话掉回地面
            petView.dropToGround()
            return
        }

        let size = window.frame.size
        let targetY = frame.maxY - 8   // 脚踩进标题栏一点，别浮在上方
        let minX = frame.minX
        let maxX = frame.maxX - size.width
        guard maxX > minX else { return }

        // x 尽量保持现状，只在越出窗口横向范围时才夹回来
        let targetX = min(max(window.frame.origin.x, minX), maxX)
        let cur = window.frame.origin
        if abs(cur.y - targetY) < 2, cur.x >= minX - 1, cur.x <= maxX + 1 {
            return   // 已经站好了
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().setFrameOrigin(NSPoint(x: targetX, y: targetY))
        }
    }

    private func log(_ message: String) {
        FileHandle.standardError.write(Data("[JjopooPet] \(message)\n".utf8))
    }

    // MARK: - 右键菜单

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()

        menu.addItem(withTitle: "jjopoo", action: nil, keyEquivalent: "")
        menu.addItem(.separator())

        // 动作平铺出来菜单太长，收进子菜单（和状态菜单共用一个构建函数）
        let poseItem = NSMenuItem(title: "换个动作", action: nil, keyEquivalent: "")
        poseItem.submenu = buildPoseSubmenu()
        menu.addItem(poseItem)

        menu.addItem(.separator())

        let center = NSMenuItem(
            title: "回到屏幕底部",
            action: #selector(recenter),
            keyEquivalent: ""
        )
        center.target = self
        menu.addItem(center)

        menu.addItem(.separator())

        // 设置项也放这里——菜单栏图标在刘海机上可能被挤进刘海看不见，
        // 右键菜单是唯一保证够得着的入口。菜单每次右键都重建，
        // 状态直接在这里算，不用 delegate 刷新。
        let login = makeItem("开机自启", #selector(toggleLoginItem))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        let night = makeItem("夜间作息（23:00–7:00 睡觉）", #selector(toggleNightMode))
        night.state = petView.nightModeEnabled ? .on : .off
        menu.addItem(night)

        let breakItem = NSMenuItem(title: "休息提醒", action: nil, keyEquivalent: "")
        let breakMenu = NSMenu()
        for minutes in [0, 30, 45, 60] {
            let item = NSMenuItem(
                title: minutes == 0 ? "关闭" : "每 \(minutes) 分钟",
                action: #selector(setBreakInterval(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = minutes
            item.state = (minutes == petView.breakIntervalMinutes) ? .on : .off
            breakMenu.addItem(item)
        }
        breakItem.submenu = breakMenu
        menu.addItem(breakItem)

        let perchItem = makeItem("站在窗口上（需辅助功能权限）", #selector(togglePerch))
        perchItem.state = perchEnabled ? .on : .off
        menu.addItem(perchItem)

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: "退出 jjopoo",
            action: #selector(quit),
            keyEquivalent: "q"
        )
        quit.target = self
        menu.addItem(quit)

        return menu
    }

    /// 「换个动作」子菜单，右键菜单和状态菜单共用。
    private func buildPoseSubmenu() -> NSMenu {
        let poseMenu = NSMenu()
        for pose in Asset.selectable {
            let item = NSMenuItem(
                title: pose.displayName,
                action: #selector(selectPose(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = pose
            item.state = (petView.currentPose == pose) ? .on : .off
            poseMenu.addItem(item)
        }
        return poseMenu
    }

    @objc private func selectPose(_ sender: NSMenuItem) {
        guard let pose = sender.representedObject as? Asset else { return }
        petView.setPose(pose)
    }

    @objc private func recenter() {
        hasBeenMoved = false
        positionAtBottomCenter()
        // 也要清掉存档，否则下次启动又跳回原来那个位置——
        // 用户点「回到屏幕底部」的意思就是不想要那个位置了。
        UserDefaults.standard.removeObject(forKey: Self.savedOriginKey)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        return true
    }
}
