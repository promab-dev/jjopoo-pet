import AppKit

// SPM 可执行目标的入口。使用 main.swift 而不是 @main，
// 因为 main.swift 里的顶层代码本身就是程序入口。
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate

// .accessory = 不显示 Dock 图标，也不出现在 Cmd+Tab 里，
// 但仍然可以显示窗口。这是桌面宠物应用的标准做法。
app.setActivationPolicy(.accessory)

app.run()
