import AppKit

/// jjopoo 的动作。
///
/// 素材是 PNG 序列帧，放在项目根目录 `assets/frames/<动作名>/NN.png`，
/// `run.sh` 会在构建时同步进 bundle（扁平化成 `<动作名>_NN.png`）。
///
/// 当前用的是 simple-motion 素材包：11 组动作 / 112 帧，全部派生自同一张
/// canonical master。稳定动作保持完全相同的 alpha 轮廓——这是上一版
/// 「宠物在原地忽大忽小」的解法（那一版每帧身体宽度有 10% 浮动）。
///
/// 每帧的显示时长来自素材包的 `animation-manifest.json`。那份 JSON 是
/// 素材作者的权威数据，这里内嵌成常量而不是运行时解析——动作是写死在
/// 交互逻辑里的，多一个可能解析失败的外部文件没有好处。
/// 换素材时对照 manifest 更新这里即可。
enum Asset: String, CaseIterable {

    // 静息
    case idle      = "idle"        // 待机 —— 默认
    case sleep     = "sleep"       // 站着打盹 —— 播完后循环尾段呼吸
    case sleepLying = "sleep-lying" // 躺下睡 —— 闲置超时走这个，醒来要倒放

    // 移动（原地踏步，位移由窗口负责）
    case moveLeft  = "move-left"
    case moveRight = "move-right"

    // 反应
    case clicked   = "clicked"     // 被单击
    case wave      = "wave"        // 打招呼

    // 拖拽/抛掷：拎耳朵 → 上抛/掉落 →（重）落地；撞墙插播
    case dragEar   = "drag-ear"
    case tossUp    = "toss-up"        // vy > 0 时循环
    case fall      = "fall"           // vy ≤ 0 时循环
    case land      = "land"           // 轻落地
    case hardLand  = "hard-land"      // 冲击 ≥720pt/s：压扁→回弹→晕圈眼
    case wallBumpLeft  = "wall-bump-left"   // 撞左边缘插播
    case wallBumpRight = "wall-bump-right"  // 撞右边缘插播

    // 视线跟随（8 个方向 × 4 个耳朵相位；方向由鼠标决定，耳朵非匀速轻抖）
    case look      = "look"

    /// look 的帧排布：`帧号 = 方向序号 * 耳朵相位数 + 相位`。
    static let lookDirectionCount = 8
    static let lookEarPhaseCount = 4

    // MARK: - 帧数据

    /// 帧数。
    var frameCount: Int {
        switch self {
        case .tossUp:                                return 4
        case .fall:                                  return 8
        case .wallBumpLeft, .wallBumpRight:          return 2
        case .clicked, .dragEar, .land, .hardLand:   return 6
        case .sleep:                                 return 8
        case .idle:                                  return 10
        case .wave, .moveLeft, .moveRight:           return 12
        case .look:                                  return 32
        case .sleepLying:                            return 20
        }
    }

    /// 每帧显示时长（秒）。来自 manifest 的 `durationsMs`。
    ///
    /// `look` 的时长只作占位；运行时由 PetView 的非匀速单次计时器
    /// 驱动耳朵相位，方向仍是直接查帧。
    var durations: [TimeInterval] {
        let ms: [Int]
        switch self {
        case .idle:
            // 眨眼循环：长停顿 → 6 帧快速眨眼 → 长停顿（第十次素材更新
            // 加了中间帧）。别改回均匀值。
            ms = [420, 220, 80, 40, 55, 65, 80, 40, 220, 460]
        case .moveLeft, .moveRight:
            ms = Array(repeating: 90, count: 12)
        case .wave:
            // 12 帧弧线：快起 → 顶点略停（80/80）→ 对称收回
            ms = [55, 60, 60, 65, 65, 80, 80, 65, 65, 60, 60, 55]
        case .clicked:
            ms = Array(repeating: 100, count: 6)
        case .dragEar:
            ms = Array(repeating: 85, count: 6)
        case .tossUp:
            ms = [95, 85, 105, 95]
        case .fall:
            ms = [95, 85, 90, 80, 100, 85, 95, 80]
        case .hardLand:
            // 压扁→深压→回弹→站起→晕圈眼 A→B（晕的两帧刻意放慢）
            ms = [70, 80, 95, 110, 165, 180]
        case .wallBumpLeft, .wallBumpRight:
            ms = [65, 85]
        case .land:
            ms = Array(repeating: 95, count: 6)
        case .sleep:
            // 前 4 帧是趴下的过程，后 4 帧是睡着后的呼吸，明显放慢
            ms = [180, 180, 180, 180, 320, 320, 320, 320]
        case .sleepLying:
            // 0–15 是站立→蹲下→趴地→侧转→蜷起的完整过程（节奏由快到慢），
            // 16–19 是睡着后的呼吸。逐帧时长照抄 manifest，别改成统一值——
            // 中段那几帧 105/110ms 是刻意加快的重心转移，拉平会变得很拖沓。
            // 呼吸段（16-19）是非匀速的：长静止 → 快吸气 → 缓呼气 →
            // 中停顿，和 idle 眨眼同思路。别改回匀速 320。
            ms = [160, 160, 170, 120, 120, 110, 115, 105,
                  115, 105, 115, 105, 110, 110, 110, 180,
                  1180, 95, 145, 720]
        case .look:
            ms = Array(repeating: 120, count: 32)  // 用不到，占位
        }
        return ms.map { TimeInterval($0) / 1000 }
    }

    /// 是否无限循环。false = 播一次，播完由调用方决定回到哪。
    ///
    /// move-left / move-right 不整段循环：帧 0 是正面 idle（起步衔接）、
    /// 帧 7 是近 idle（收步衔接），整段循环会每轮闪一次正面，表现为
    /// 「走路时正面和侧面反复切换」。它们走 loopSegment 只循环侧身段。
    var loops: Bool {
        switch self {
        case .idle, .dragEar, .tossUp:
            return true
        default:
            return false
        }
    }

    /// 播完整段后要循环的尾段区间。
    ///
    /// 目前只有 `sleep`：0–7 帧是「趴下睡着」的完整过程，播完后在
    /// 4–7 帧之间循环，形成呼吸起伏。直接整段循环的话会看起来像
    /// 反复躺下又起来。
    var loopSegment: ClosedRange<Int>? {
        switch self {
        case .sleep:      return 4...7
        case .sleepLying: return 16...19
        // 只循环纯步态帧。12 帧结构：0 = idle，1–3 = 渐进转身入场，
        // 4–8 = 五张恒定转角的步态键，9–11 = 渐进收步（帧 11 距 idle
        // 仅 1.3px）。起步播 0→3，循环 4–8，收步 finishCurrentCycle
        // 播到帧 11 再接 idle——走↔站的过渡帧就在素材里。
        case .moveLeft, .moveRight:
                          return 4...8
        default:          return nil
        }
    }

    /// 醒来时要倒放的区间（从高到低），播完回到 `idle`。
    ///
    /// `sleep-lying` 专用：manifest 的 `wakePlayback` 指明从第 14 帧倒放到
    /// 第 0 帧。**起点是 14 不是 19**——15–19 是躺平后的呼吸起伏，
    /// 倒放它们只会原地抖动；14 才是「蜷紧」那一帧，从它开始倒放才是
    /// 一段完整的「撑起来→站直」。
    var wakeReverseFrom: Int? {
        switch self {
        case .sleepLying: return 14
        default:          return nil
        }
    }

    // MARK: - 拖拽锚点

    /// 拖拽时贴合鼠标的局部坐标（素材像素，**左上角原点**）。
    /// 来自 manifest 的 `mouseAnchor`，落在画面右侧耳朵附近。
    static let dragAnchorInPixels = CGPoint(x: 112, y: 8)

    /// 素材单帧尺寸（像素）。
    static let cellSize = NSSize(width: 192, height: 208)

    /// 把锚点换算成窗口坐标系里的偏移（点，**左下角原点**）。
    ///
    /// 两处转换缺一不可：
    /// 1. 缩放——窗口尺寸和素材像素尺寸不一样
    /// 2. 翻转 y——素材是左上原点，AppKit 窗口是左下原点
    ///
    /// 返回值含义：锚点相对**窗口左下角**的位置。
    static func dragAnchorOffset(in windowSize: NSSize) -> NSPoint {
        let scaleX = windowSize.width / cellSize.width
        let scaleY = windowSize.height / cellSize.height
        return NSPoint(
            x: dragAnchorInPixels.x * scaleX,
            y: (cellSize.height - dragAnchorInPixels.y) * scaleY
        )
    }

    // MARK: - 显示名

    var displayName: String {
        switch self {
        case .idle:      return "发呆"
        case .sleep:     return "打盹"
        case .sleepLying: return "躺下睡"
        case .moveLeft:  return "向左走"
        case .moveRight: return "向右走"
        case .clicked:   return "被戳"
        case .wave:      return "打招呼"
        case .dragEar:   return "被拎耳朵"
        case .tossUp:    return "飞出去"
        case .fall:      return "掉下去"
        case .land:      return "落地"
        case .hardLand:  return "摔懵了"
        case .wallBumpLeft:  return "撞到左边"
        case .wallBumpRight: return "撞到右边"
        case .look:      return "看着你"
        }
    }

    // MARK: - 资源定位

    /// 帧文件名。素材同步进 bundle 时会扁平化成 `<动作名>_NN.png`，
    /// 因为 SPM 的 `.process` 会把子目录结构压平，保留目录名当前缀
    /// 才不会让各动作的 `00.png` 互相覆盖。
    func frameURL(_ index: Int) -> URL? {
        let name = String(format: "%@_%02d", rawValue, index)
        return Bundle.module.url(forResource: name, withExtension: "png")
    }

    /// 素材是否齐全（只查第一帧，缺了整组通常都缺）。
    var isAvailable: Bool { frameURL(0) != nil }

    // MARK: - 分组

    /// 右键菜单里可以手动选的动作。
    /// 掉落 / 落地 / 视线这类是交互中间态，手动选没意义，不放进去。
    static let selectable: [Asset] = [
        .idle, .moveLeft, .moveRight, .wave, .sleep, .sleepLying
    ]
}
