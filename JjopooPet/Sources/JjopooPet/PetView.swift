import AppKit
import QuartzCore

/// 专门显示序列帧的单图层画布。
///
/// 不使用 `NSImageView.image`：在 layer-backed 窗口中，`contents` 的隐式
/// 过渡可能把上一帧短暂保留下来。睁眼帧接闭眼帧时，两张脸便会叠成
/// 「四只眼睛」。这里直接替换同一个 CALayer 的 contents，并明确关闭
/// 所有隐式动画，保证任意时刻图层里只有一张 PNG。
///
/// 来自素材作者的交付包（2026-07-28），是这一版唯一的代码修复。
private final class FrameSurfaceView: NSView {

    override var isOpaque: Bool { false }

    override func makeBackingLayer() -> CALayer {
        let frameLayer = CALayer()
        frameLayer.backgroundColor = NSColor.clear.cgColor
        frameLayer.contentsGravity = .resize
        frameLayer.magnificationFilter = .linear
        frameLayer.minificationFilter = .trilinear
        frameLayer.actions = [
            "contents": NSNull(),
            "opacity": NSNull(),
            "bounds": NSNull(),
            "position": NSNull()
        ]
        return frameLayer
    }

    func show(_ image: NSImage?) {
        precondition(Thread.isMainThread, "序列帧只能在主线程更新")

        let contents: CGImage?
        if let image {
            var proposedRect = NSRect(origin: .zero, size: image.size)
            contents = image.cgImage(
                forProposedRect: &proposedRect,
                context: nil,
                hints: nil
            )
        } else {
            contents = nil
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.removeAllAnimations()
        layer?.contents = contents
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = window?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor
            ?? 2
        CATransaction.commit()
    }
}

/// 显示 jjopoo 并处理鼠标交互。
///
/// 状态机大致是：
///
///   idle ──点击──> clicked ──播完──> idle
///        ──双击──> wave    ──播完──> idle
///        ──悬停──> look（跟着鼠标转头）──移开──> idle
///        ──拖拽──> drag-ear ──松手──> 抛掷物理（重力+出手速度）──触地──> land ──> idle
///        ──发呆 6-14s──> 掷骰子：散步 50% / 东张西望 30% / 打盹 20%
///                        └─预算 1-3 次/轮共用，用完安静下来，交互后重置
///        ──闲置 20s──> sleep-lying（趴下睡，尾段循环呼吸）
///                        └─任何交互─> 倒放 14→0 起身 ──> idle
///
/// idle 是唯一的「家」，所有一次性动作播完都回到它。
final class PetView: NSView {

    private let frameSurface = FrameSurfaceView()

    /// 已加载的帧播放器，按动作缓存。素材缺失的动作不在表里。
    private var players: [Asset: FramePlayer] = [:]
    private var currentPlayer: FramePlayer?

    /// 当前正在播的动作。
    private var displayed: Asset = .idle

    /// 用户从右键菜单选定的常驻动作。默认 idle。
    /// 一次性反应（clicked / wave / land）播完回到它，而不是写死回 idle。
    private var restingPose: Asset = .idle

    private var isHovering = false
    private var isDragging = false

    /// look 素材按「方向 × 耳朵相位」排布（帧号 = 方向 × 4 + 相位）。
    /// 方向跟鼠标走，耳朵用单次 timer 串成不匀速的小抖动——
    /// 鼠标停住时也有生命感。参考素材作者交付包的实现。
    private var lookDirectionIndex = 0
    private var lookEarPhase = 0
    private var lookEarSequenceIndex = 0
    private var lookEarTimer: Timer?
    private static let lookEarSequence = [1, 2, 0, 3, 2, 0]

    // MARK: 摸手触发挥手

    /// 会挥的那只手在 idle 里的静止位置（素材像素，左上原点）。
    /// 用 idle/00 和 wave/03 的差异像素测出来：中心 (139, 151)。
    private static let pawCenterInPixels = CGPoint(x: 139, y: 151)

    /// 手掌区半径（素材像素，随窗口缩放）。34 盖住手臂静止区
    /// x128-149 / y121-167 加一点余量，和耳尖抓取区（顶部）不重叠。
    private static let pawRadiusInPixels: CGFloat = 34

    /// 鼠标在不在手掌区（边沿触发用：出去再进来才会再挥）。
    private var mouseInPawZone = false

    /// 上次摸手挥手的时间，3s 冷却——防止在手掌区边界来回蹭连发。
    private var lastPawWave: TimeInterval = 0

    /// 本次拖拽是否用耳尖锚点。按下点在耳朵附近才用——从肚子、脚上
    /// 抓起来还硬吸附到耳尖的话，宠物会蹿出去半个身子（用户反馈过）。
    private var dragUsesAnchor = false

    /// 就地抓取模式下，按下点相对窗口原点的偏移。拖拽全程保持不变，
    /// 效果就是「按哪儿抓哪儿」。
    private var dragGrabOffset = NSPoint.zero

    /// 按下点距耳尖多近算「抓住了耳朵」，单位是**素材像素**，用的时候
    /// 按窗口实际尺寸缩放（和锚点同一套换算）。80px 大致盖住右耳和头顶，
    /// 脸的中心离耳尖约 90px，肚子、脚都在 120px 开外。
    ///
    /// 注意别用「点」写死：窗口实际尺寸由图片固有尺寸决定（见下面
    /// mouseDragged 里的说明），改素材或修好 petSize 后窗口会变，
    /// 素材像素定义的半径不用跟着改。
    private static let earGrabRadiusInPixels: CGFloat = 80

    /// 松手后正在播 fall → land，这期间别被 hover 打断。
    private var isFalling = false

    /// 闲置计时器：一段时间没有任何交互就去睡觉。
    private var idleTimer: Timer?
    private var isSleeping = false

    /// 正在播起身动画（sleep-lying 倒放）。这期间不接受新的播放请求，
    /// 否则起身播到一半会被 hover / 点击打断，看起来像瞬移站起来。
    private var isWakingUp = false

    /// 多久没交互就睡。
    private static let sleepAfter: TimeInterval = 20

    // MARK: 自主溜达的状态

    /// 60fps 推窗口的计时器。非 nil = 正在走（自主溜达或菜单手动）。
    private var walkTimer: Timer?

    /// 走路时的亚像素 x 坐标，自己记账。
    ///
    /// **不能每 tick 从 `window.frame.origin.x` 读回来累加**——AppKit 会把
    /// 窗口原点取整，+0.6 会被 floor 吃掉：向右走时每 tick 都被拉回原值，
    /// 表现为「说要散步却一步不动」；向左走时 floor 反而多送半步，
    /// 速度膨胀到 1pt/tick。实测两种症状都出现过。
    private var walkX: CGFloat = 0

    /// 自主溜达的目的地 x（窗口原点坐标）。
    /// nil = 手动模式——菜单选的向左/向右走，走到屏幕边收步站定。
    private var walkTargetX: CGFloat?

    /// 收步中：步态循环正在播向末帧，位移继续、但不再触发到站/撞边。
    /// 没有它的话收步的最后几帧是「停住位移原地踩步」——第三处
    /// 原地踏步（用户报过）。
    private var walkSettling = false

    /// 下一次「想散步」的闹钟。
    private var wanderTimer: Timer?

    /// 这一轮还愿意折腾几次（散步/张望/打盹共用）。每次用户交互后
    /// 重置成 1–3 的随机数，用完就安静下来，让睡眠计时器自然接管。
    private var fidgetBudget = Int.random(in: 1...3)

    /// 发呆多久后开始想散步（秒，随机区间）。上限必须小于 sleepAfter，
    /// 否则预算还没用完就睡着了，永远看不到它闲逛。
    private static let wanderDelay: ClosedRange<TimeInterval> = 6...14

    /// 走路速度（点/秒）。素材步频是 8 帧 × 90ms 一个循环，
    /// 这个速度配上 96pt 宽的窗口看起来脚不打滑。
    private static let walkSpeed: CGFloat = 36

    /// 本次走路的起步时刻——前 0.4s 从 0 线性加速到全速，
    /// 配合收步的减速滑行，起步不再瞬间达到全速。
    private var walkStartedAt: TimeInterval = 0

    // MARK: 随机小动作的状态

    /// 东张西望的分步计时器。
    private var glanceTimer: Timer?

    /// 站着打盹的自动醒计时器。
    private var napTimer: Timer?

    // MARK: 抛掷重力的状态

    /// 下落物理的 60fps 计时器。非 nil = 正在空中。
    private var fallTimer: Timer?

    /// 下落速度与亚像素位置（同 walkX 的取整坑，必须自己记账）。
    private var fallVX: CGFloat = 0
    private var fallVY: CGFloat = 0
    private var fallX: CGFloat = 0
    private var fallY: CGFloat = 0

    /// 最近的拖拽轨迹采样，松手时用来估计抛掷初速度。
    private var dragSamples: [(t: TimeInterval, p: NSPoint)] = []

    /// 重力加速度（点/秒²，向下为负）。-2400 掉得干脆又不算砸。
    private static let gravity: CGFloat = -2400

    /// 落体最大速度，超过就不再加速——真掉太快穿模感很强。
    private static let terminalVelocity: CGFloat = -1600

    // MARK: 夜间作息 / 休息提醒的状态

    /// 夜间作息开关（AppDelegate 从设置里灌进来）。
    /// 开着的话 23:00–7:00 之间会自己去睡，白天到了自己起床挥手问早。
    var nightModeEnabled = false

    /// 休息提醒间隔（分钟）。0 = 关。到点走去屏幕中间挥手。
    var breakIntervalMinutes = 0 {
        didSet { armBreakTimer() }
    }

    /// 栖息控制器要避开的忙碌状态：拖拽/掉落/起身/走路中别挪它。
    var isBusyForPerch: Bool {
        isDragging || isFalling || isWakingUp || walkTimer != nil
    }

    /// 每分钟查一次表的夜间作息闹钟。
    private var nightTimer: Timer?

    /// 休息提醒闹钟。
    private var breakTimer: Timer?

    /// 起身之后要不要接一个挥手（清晨问早 / 休息提醒专用）。
    private var pendingWaveAfterWake = false

    /// 这一觉是不是夜间作息哄睡的——只有这种睡醒了才问早。
    private var sleptAtNight = false

    /// 当前这趟走路是不是去屏幕中间提醒休息——到站后挥手而不是发呆。
    private var reminderStroll = false

    private static let nightStartHour = 23
    private static let nightEndHour = 7

    /// 拖拽结束后回调，让 AppDelegate 记住新位置
    var onDragEnd: (() -> Void)?

    // MARK: - 初始化

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        // 底色实验记录：曾为稳定鼠标命中形状铺过 2% 底色（用户能看见
        // 一层灰）、又降到 1/255（命中不稳）。目前撤掉，观察新素材包
        // 表现。若「摸手连挥/hover 闪烁」复发，见 CLAUDE.md「2% 底色」
        // 条目的完整背景。
        layer?.backgroundColor = NSColor.clear.cgColor

        // 所有帧都是统一的 192×208 透明画布，直接铺满窗口。
        // FrameSurfaceView 只替换同一个 CALayer 的 contents，不会交叉淡化
        // 或残留上一帧——之前用 NSImageView 时闭眼帧接睁眼帧会叠成
        // 「四只眼睛」，就是隐式过渡造成的。
        frameSurface.wantsLayer = true
        frameSurface.layer?.contentsScale = window?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor
            ?? 2
        frameSurface.translatesAutoresizingMaskIntoConstraints = false

        // 别让图片的固有尺寸（素材 192×208）反过来撑大窗口——
        // 抗压缩默认 750 高于窗口保持尺寸的 500，Auto Layout 会把
        // petSize 静默顶掉，窗口变成素材原始尺寸（踩过的坑）。
        // 压到 250 之后窗口尺寸由 petSize 说了算。
        frameSurface.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        frameSurface.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        frameSurface.setContentHuggingPriority(.defaultLow, for: .horizontal)
        frameSurface.setContentHuggingPriority(.defaultLow, for: .vertical)

        addSubview(frameSurface)
        NSLayoutConstraint.activate([
            frameSurface.leadingAnchor.constraint(equalTo: leadingAnchor),
            frameSurface.trailingAnchor.constraint(equalTo: trailingAnchor),
            frameSurface.topAnchor.constraint(equalTo: topAnchor),
            frameSurface.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        preloadAssets()

        // 夜间作息的表常开着，开关只影响 tick 里做不做事
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            self?.nightTick()
        }
        RunLoop.main.add(t, forMode: .common)
        nightTimer = t
    }

    /// 启动时把所有素材解析好，避免切换动作时卡顿。
    /// 88 帧 PNG 一次性解码，换来切换零延迟——桌宠总共就这么点素材，值得。
    private func preloadAssets() {
        var loaded = 0
        for asset in Asset.allCases {
            if let player = FramePlayer.load(asset) {
                players[asset] = player
                loaded += 1
            } else {
                log("⚠️ 缺少或无法解析 \(asset.rawValue)（\(asset.displayName)）")
            }
        }

        if players.isEmpty {
            log("素材还没提供，显示占位图形")
        } else {
            log("已加载 \(loaded)/\(Asset.allCases.count) 组动作")
        }
    }

    // MARK: - 播放

    /// 播放某个动作。素材缺失时回退：先试常驻动作，再试占位图形。
    func play(_ asset: Asset) {
        // 起身动画不能被打断，播完它自己会接回 restingPose。
        // 例外：拖拽和右键菜单选动作是明确的用户意图，优先级更高。
        if isWakingUp, !isDragging, asset != restingPose { return }

        // 不变量：只有画面上在走路时腿才动。切到任何非走路动画
        // （look / clicked / drag-ear / sleep…）都立刻停住窗口位移，
        // 否则会出现「站着不动却在滑行」。
        // 反向同样成立：画面在走路，窗口就必须在动——被打断后经
        // play(restingPose) 回到走路时要补上位移计时器，否则会在
        // 屏幕中间原地踏步（用户报过）。目的地由调用方先设置，
        // 这里补的是无目的地的手动模式。
        if asset != .moveLeft, asset != .moveRight {
            stopWalking()
        } else if walkTimer == nil {
            startWalkTimer()
        }
        // 同理：画面不是抛掷/落地类动画就停掉下落物理，
        // 防止菜单等中途切动作后窗口还在往下滑。
        let physicsAnims: Set<Asset> = [.tossUp, .fall, .land,
                                        .hardLand, .wallBumpLeft, .wallBumpRight]
        if !physicsAnims.contains(asset) {
            stopFallPhysics()
        }
        // 离开 look 就停掉耳朵轻抖的计时器
        if asset != .look {
            stopLookEarWiggle()
        }

        guard let player = players[asset] else {
            if asset != restingPose, players[restingPose] != nil {
                play(restingPose)
            } else {
                showPlaceholder()
            }
            return
        }

        // 走到这里说明这次播放确实生效了，起身流程作废
        isWakingUp = false

        currentPlayer?.stop()
        currentPlayer = player
        displayed = asset
        isSleeping = (asset == .sleep || asset == .sleepLying)

        player.onFrame = { [weak self] image in
            self?.frameSurface.show(image)
        }

        player.onFinish = { [weak self] in
            self?.animationFinished(asset)
        }

        player.play(loops: asset.loops)
    }

    /// 一次性动作播完之后决定去哪。
    private func animationFinished(_ finished: Asset) {
        switch finished {
        case .wallBumpLeft, .wallBumpRight:
            // 撞墙缩完，按当前竖直速度接回空中动画
            if fallTimer != nil {
                play(fallVY > 0 ? .tossUp : .fall)
            } else if !isDragging {
                play(restingPose)
                restartIdleTimer()
            }

        case .fall:
            if fallTimer != nil {
                // 还在空中（高处抛下 4 帧不够掉到地）：循环翻滚，
                // 真正的落地由 fallTick 摸到地面时触发
                play(.fall)
            } else {
                // 已经贴地（或原地跌落的老路径）：直接落地
                play(.land)
            }

        case .land, .hardLand:
            isFalling = false
            // 落地后如果鼠标还在身上，就转成看着鼠标
            play(isHovering ? .look : restingPose)
            if isHovering {
                updateLookDirection()
                startLookEarWiggle()
            }
            restartIdleTimer()

        default:
            // clicked / wave 之类的一次性反应，回到常驻动作
            guard !isDragging, !isFalling else { return }
            play(isHovering ? .look : restingPose)
            if isHovering {
                updateLookDirection()
                startLookEarWiggle()
            }
            restartIdleTimer()
        }
    }

    /// 设定常驻动作（右键菜单用）。
    func setPose(_ asset: Asset) {
        resetFidgetBudget()

        // 从走路切回发呆：先停位移，让步态循环走到近 idle 的末帧再站定
        // （和 finishStroll 同理，来自参考工程的细节）。
        if asset == .idle,
           displayed == .moveLeft || displayed == .moveRight,
           let player = currentPlayer {
            restingPose = .idle
            walkTargetX = nil
            walkSettling = true    // 收步期间位移继续，播完才停
            player.onFinish = { [weak self] in
                guard let self, !self.isDragging, !self.isFalling else { return }
                self.stopWalking()
                self.play(.idle)
                self.restartIdleTimer()
            }
            player.finishCurrentCycle()
            restartIdleTimer()
            log("切换动作 → 发呆（收步）")
            return
        }

        restingPose = asset
        play(asset)
        // 菜单选的向左/向右走：play() 里的反向不变量会自动启动位移，
        // 走到屏幕边缘收步站定（不原地踏步），常驻动作随之回到发呆。
        restartIdleTimer()
        log("切换动作 → \(asset.displayName)")
    }

    var currentPose: Asset { restingPose }

    // MARK: - 视线跟随

    /// 让 jjopoo 朝鼠标方向看。
    ///
    /// `look` 的每一帧对应一个方向（当前素材 8 帧 = 每 45° 一档，第 0 帧是 0°）。
    /// 它不是时序动画，所以直接按角度选帧、停在那儿，不启动计时器。
    /// 鼠标是否落在手掌附近（换算到素材像素坐标系判定）。
    private func mouseNearPaw() -> Bool {
        guard let window else { return false }
        let mouse = NSEvent.mouseLocation
        let size = window.frame.size
        let scaleX = size.width / Asset.cellSize.width
        let scaleY = size.height / Asset.cellSize.height
        let localX = (mouse.x - window.frame.origin.x) / scaleX
        let assetY = Asset.cellSize.height
                   - (mouse.y - window.frame.origin.y) / scaleY
        let dx = localX - Self.pawCenterInPixels.x
        let dy = assetY - Self.pawCenterInPixels.y
        return dx * dx + dy * dy
            <= Self.pawRadiusInPixels * Self.pawRadiusInPixels
    }

    private func updateLookDirection() {
        guard displayed == .look,
              players[.look] != nil,
              let window
        else { return }

        // 鼠标相对宠物中心的方向（屏幕坐标，y 向上）
        let center = NSPoint(x: window.frame.midX, y: window.frame.midY)
        let mouse = NSEvent.mouseLocation
        let dx = mouse.x - center.x
        let dy = mouse.y - center.y

        // 鼠标正好在中心时保持当前帧，避免角度抖动
        guard abs(dx) > 1 || abs(dy) > 1 else { return }

        // atan2 给出 -180…180，转成 0…360
        var degrees = atan2(dy, dx) * 180 / .pi
        if degrees < 0 { degrees += 360 }

        // 固定按 8 个方向算，**不能拿 look 总帧数 32 来均分**——
        // 32 帧是「8 方向 × 4 耳朵相位」，不是 32 个方向。
        let step = 360.0 / Double(Asset.lookDirectionCount)
        lookDirectionIndex =
            Int((degrees / step).rounded()) % Asset.lookDirectionCount
        showCurrentLookFrame()
    }

    /// 按「方向 × 相位」公式落帧。
    private func showCurrentLookFrame() {
        guard displayed == .look, let player = players[.look] else { return }
        let index = lookDirectionIndex * Asset.lookEarPhaseCount + lookEarPhase
        player.showFrame(at: index)
    }

    // MARK: - 耳朵轻抖（look 专用）

    /// 悬停盯人时耳朵偶尔抖一下。抖起快、回弹稍慢、中性停顿随机——
    /// 匀速循环会像机械钟摆，非匀速才像活物。
    private func startLookEarWiggle() {
        stopLookEarWiggle()
        lookEarPhase = 0
        lookEarSequenceIndex = 0
        showCurrentLookFrame()
        scheduleLookEarTick(after: Double.random(in: 0.45...1.05))
    }

    private func scheduleLookEarTick(after delay: TimeInterval) {
        guard isHovering, displayed == .look else { return }

        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            guard let self, self.isHovering, self.displayed == .look else { return }

            let sequence = Self.lookEarSequence
            self.lookEarPhase = sequence[self.lookEarSequenceIndex]
            self.lookEarSequenceIndex =
                (self.lookEarSequenceIndex + 1) % sequence.count
            self.showCurrentLookFrame()

            // 峰值至少保留约 0.14s，小于这个值在 96×104 pt 下肉眼来不及看到
            let nextDelay: TimeInterval
            switch self.lookEarPhase {
            case 1, 3: nextDelay = Double.random(in: 0.13...0.17)
            case 2:    nextDelay = Double.random(in: 0.16...0.21)
            default:   nextDelay = Double.random(in: 0.55...1.20)
            }
            self.scheduleLookEarTick(after: nextDelay)
        }
        RunLoop.main.add(t, forMode: .common)
        lookEarTimer = t
    }

    private func stopLookEarWiggle() {
        lookEarTimer?.invalidate()
        lookEarTimer = nil
        lookEarPhase = 0
        lookEarSequenceIndex = 0
    }

    // MARK: - 闲置 / 睡眠

    /// 重置闲置计时器。任何交互都应该调用它。
    private func restartIdleTimer() {
        idleTimer?.invalidate()
        guard !isDragging, !isFalling, !isWakingUp else { return }

        let t = Timer(timeInterval: Self.sleepAfter, repeats: false) { [weak self] _ in
            guard let self, !self.isDragging, !self.isFalling, !self.isHovering,
                  !self.isWakingUp, !self.isSleeping,
                  self.walkTimer == nil   // 正在散步就别睡——横穿大屏要 40s+，比睡眠计时长
            else { return }
            // 闲置超时躺下睡，不是站着打盹——素材作者推荐的流程
            self.play(.sleepLying)
            // 夜里睡着的记一笔，睡醒了要问早
            self.sleptAtNight = self.nightModeEnabled && self.isNightNow()
            self.log("闲置 \(Int(Self.sleepAfter))s，躺下睡了")
        }
        RunLoop.main.add(t, forMode: .common)
        idleTimer = t

        scheduleWander()
    }

    /// 交互唤醒：如果在睡就先醒过来。
    ///
    /// - Returns: true 表示正在播放起身动画，调用方应当**放弃**自己那次
    ///   播放——否则会把起身动画打断，看起来像从趴着瞬移到站着。
    @discardableResult
    private func wakeIfSleeping() -> Bool {
        guard isSleeping else { return false }
        isSleeping = false

        // 躺着睡要先倒放起身；站着打盹没有起身过程，直接醒
        guard displayed == .sleepLying,
              let from = Asset.sleepLying.wakeReverseFrom,
              let player = players[.sleepLying]
        else {
            log("被吵醒了")
            return false
        }

        isWakingUp = true
        currentPlayer?.stop()
        currentPlayer = player
        player.onFrame = { [weak self] image in
            self?.frameSurface.show(image)
        }
        player.onFinish = { [weak self] in
            guard let self else { return }
            self.isWakingUp = false
            if self.pendingWaveAfterWake {
                // 起床要打招呼的场景：清晨醒来 / 休息提醒把它叫醒
                self.pendingWaveAfterWake = false
                self.play(.wave)
            } else {
                self.play(self.isHovering ? .look : self.restingPose)
                if self.isHovering {
                    self.updateLookDirection()
                    self.startLookEarWiggle()
                }
            }
            self.restartIdleTimer()
        }
        // 趴到一半（还没到 14）就被吵醒：从当前帧倒回去。
        // 呼吸循环里（16–19）照旧从 14 起，跳过纯呼吸帧。
        let start = min(from, player.currentIndex)
        player.playReverse(from: start)
        log("被吵醒了，正在起身（从第 \(start) 帧倒放）")
        return true
    }

    // MARK: - 自主溜达

    /// 预约下一次「想散步」。只在常驻动作是发呆、预算没用完时才会真的走；
    /// 到点时如果正被打扰（悬停/拖拽/睡觉…）就静默放弃，等下一轮
    /// restartIdleTimer 重新预约。
    private func scheduleWander(_ delayRange: ClosedRange<TimeInterval> = PetView.wanderDelay) {
        wanderTimer?.invalidate()
        guard restingPose == .idle, fidgetBudget > 0 else { return }

        let delay = TimeInterval.random(in: delayRange)
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            guard let self, !self.isDragging, !self.isFalling, !self.isHovering,
                  !self.isSleeping, !self.isWakingUp,
                  self.walkTimer == nil, self.displayed == .idle
            else { return }
            self.startFidget()
        }
        RunLoop.main.add(t, forMode: .common)
        wanderTimer = t
    }

    /// 掷骰子决定这次干什么：散步 50%、东张西望 30%、站着打盹 20%。
    ///
    /// 散步曾因旧素材原地碎步观感差而下线；换上带 3/4 侧身转向、
    /// 首尾无缝衔接的新走路素材后（2026-07-28 第五次更新），
    /// 经用户确认恢复。
    private func startFidget() {
        switch Int.random(in: 0..<10) {
        case 0..<5:  startStroll()
        case 5..<8:  startGlance()
        default:     startNap()
        }
    }

    /// 起步：在当前屏幕可见区域里随机挑一个至少 80pt 远的目的地走过去。
    /// y 保持不变——被拖到半空就有可能在半空散步，等「抛掷重力」
    /// 实现后自然消失，先不为它做特殊处理。
    private func startStroll() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let minX = visible.minX
        let maxX = visible.maxX - window.frame.width
        guard maxX > minX else { return }

        let current = window.frame.origin.x
        // 随机试几次，找不到够远的目的地（窗口贴边+屏幕太窄）就算了
        var target: CGFloat?
        for _ in 0..<8 {
            let candidate = CGFloat.random(in: minX...maxX)
            if abs(candidate - current) >= 80 { target = candidate; break }
        }
        guard let target else { return }

        fidgetBudget -= 1
        walkTargetX = target
        play(target < current ? .moveLeft : .moveRight)
        startWalkTimer()
        restartIdleTimer()   // 散步算活动，睡眠计时重新数
        log("想散步了，溜达去 x=\(Int(target))（还剩 \(fidgetBudget) 次兴致）")
    }

    private func startWalkTimer() {
        walkTimer?.invalidate()
        // 亚像素记账的起点取当前窗口位置，之后只在 walkX 上累加
        walkX = window?.frame.origin.x ?? 0
        walkStartedAt = CACurrentMediaTime()
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.walkTick()
        }
        // .common 模式：菜单打开时腿也不冻结
        RunLoop.main.add(t, forMode: .common)
        walkTimer = t
    }

    /// 每帧挪一小步。方向跟着当前播放的动画走——画面朝哪边走，窗口就往哪边挪。
    private func walkTick() {
        guard let window, let screen = window.screen ?? NSScreen.main else {
            stopWalking()
            return
        }
        let visible = screen.visibleFrame
        let minX = visible.minX
        let maxX = visible.maxX - window.frame.width

        // 起步 0.4s 线性加速；起步动画（idle→转身）也正好在这段时间播
        let elapsed = CACurrentMediaTime() - walkStartedAt
        let speedFactor = CGFloat(min(1.0, elapsed / 0.4))
        let step = Self.walkSpeed * speedFactor / 60
        let dx: CGFloat = (displayed == .moveLeft) ? -step : step
        walkX = min(max(walkX + dx, minX), maxX)
        window.setFrameOrigin(NSPoint(x: walkX.rounded(), y: window.frame.origin.y))

        guard !walkSettling else { return }   // 收步中：只保持位移

        if let target = walkTargetX {
            // 自主溜达：到站或撞边都算走完
            let arrived = (dx < 0 && walkX <= target) || (dx > 0 && walkX >= target)
            let hitEdge = walkX <= minX || walkX >= maxX
            if arrived || hitEdge { finishStroll() }
        } else if walkX <= minX || walkX >= maxX {
            // 手动模式（菜单选的向左/向右走）：走到屏幕边就收步站定，
            // 不原地踏步（用户反馈「原地踏步好奇怪」）。常驻动作回到发呆，
            // 否则 finishStroll 播 restingPose(=move) 又会原地播走路动画。
            restingPose = .idle
            finishStroll()
            log("走到屏幕边了，停下")
        }
    }

    /// 到站收工。普通散步回到发呆；休息提醒的走动到站后挥手。
    ///
    /// 不立即切动画：先让步态循环播到末帧（新版走路素材帧 7 回到
    /// 近似 idle），再接下一个动作——直接切会在抬脚帧瞬间站直。
    private func finishStroll() {
        let wasReminder = reminderStroll
        reminderStroll = false

        guard let player = currentPlayer,
              displayed == .moveLeft || displayed == .moveRight
        else {
            stopWalking()
            play(wasReminder ? .wave : restingPose)
            restartIdleTimer()
            return
        }

        // 收步：位移不停（walkSettling 挡住重复到站），步态播到末帧
        // 才真正停腿——先停位移会出现原地踩步的半秒
        walkTargetX = nil
        walkSettling = true

        player.onFinish = { [weak self] in
            guard let self, !self.isDragging, !self.isFalling else { return }
            self.stopWalking()
            self.play(wasReminder ? .wave : self.restingPose)
            self.restartIdleTimer()
            // 刚走完要站一会儿再折腾（用户反馈「到站立马睡不自然」）：
            // 下一次小动作至少隔 10s，盖过 restartIdleTimer 里的默认预约
            self.scheduleWander(10...16)
        }
        player.finishCurrentCycle()
        log(wasReminder ? "到屏幕中间了，收步挥手提醒休息" : "到了，收步继续发呆")
    }

    /// 停下腿。只管窗口位移，不碰动画——动画由 play() 负责切换。
    /// 中途被打断的话，休息提醒的「到站挥手」也一并作废。
    private func stopWalking() {
        walkTimer?.invalidate()
        walkTimer = nil
        walkTargetX = nil
        walkSettling = false
        reminderStroll = false
    }

    /// 用户来交互了：兴致重置，之后又有 1–3 次找事做的机会。
    private func resetFidgetBudget() {
        fidgetBudget = Int.random(in: 1...3)
    }

    // MARK: - 随机小动作

    /// 东张西望：用 look 的方向帧左右扫视两三下，然后回去发呆。
    /// 和悬停的视线跟随共用素材，但这是自发的，不看鼠标。
    private func startGlance() {
        guard let player = players[.look] else { return }
        fidgetBudget -= 1
        play(.look)
        restartIdleTimer()
        // 方向序列：4=正左 0=正右 3=左上 1=右上，随机挑一套
        let sequences: [[Int]] = [[4, 0], [0, 4], [4, 0, 1], [0, 4, 3]]
        glanceStep(player: player, dirs: sequences.randomElement()!)
        log("东张西望")
    }

    private func glanceStep(player: FramePlayer, dirs: [Int]) {
        // 被打扰（悬停接管了 look、或被拖走）就中止，交互优先
        guard displayed == .look, !isHovering, !isDragging, !isFalling else { return }
        guard let dir = dirs.first else {
            play(restingPose)
            restartIdleTimer()
            return
        }
        // dirs 里存的是方向序号，落帧要乘相位数（用中性耳朵相位 0）
        player.showFrame(at: dir * Asset.lookEarPhaseCount)
        let t = Timer(timeInterval: 0.7, repeats: false) { [weak self] _ in
            self?.glanceStep(player: player, dirs: Array(dirs.dropFirst()))
        }
        RunLoop.main.add(t, forMode: .common)
        glanceTimer = t
    }

    /// 站着打个盹（sleep 素材）：6–10s 后自己醒，中途任何交互也能吵醒。
    /// 这就是当初把 sleep 留在素材库里的用途——轻量表情动作。
    private func startNap() {
        guard players[.sleep] != nil else { startStroll(); return }
        fidgetBudget -= 1
        play(.sleep)          // isSleeping 会置位，交互唤醒走「直接醒」分支
        restartIdleTimer()
        log("站着打起了盹")

        let t = Timer(timeInterval: .random(in: 6...10), repeats: false) { [weak self] _ in
            // 已经被吵醒/拖走/真睡着了就不管
            guard let self, self.displayed == .sleep, self.isSleeping,
                  !self.isDragging, !self.isHovering else { return }
            self.isSleeping = false
            self.play(self.restingPose)
            self.restartIdleTimer()
            self.log("盹醒了")
        }
        RunLoop.main.add(t, forMode: .common)
        napTimer = t
    }

    // MARK: - 抛掷重力

    /// 松手起跳：从最近 ~0.1s 的拖拽轨迹估计初速度，交给重力。
    /// 本来就贴着地面的话不做物理，保持原来「原地跌落」的行为。
    private func startFallPhysics() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let ground = screen.visibleFrame.minY
        guard window.frame.origin.y > ground + 1 else { return }

        var vx: CGFloat = 0
        var vy: CGFloat = 0
        if let last = dragSamples.last {
            // 找 30–120ms 之前的样本做基准；拖着不动再松手时找不到，
            // 退到最老的样本——位移小时间长，速度自然趋近 0
            let ref = dragSamples.first { last.t - $0.t <= 0.12 && last.t - $0.t >= 0.03 }
                   ?? dragSamples.first
            if let ref, last.t > ref.t {
                let dt = CGFloat(last.t - ref.t)
                vx = (last.p.x - ref.p.x) / dt
                vy = (last.p.y - ref.p.y) / dt
            }
        }
        // 甩得再猛也封顶，不然一挥手宠物横穿三块屏幕
        fallVX = max(min(vx, 700), -700)
        fallVY = max(min(vy, 600), -300)
        fallX = window.frame.origin.x
        fallY = window.frame.origin.y

        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.fallTick()
        }
        RunLoop.main.add(t, forMode: .common)
        fallTimer = t

        // 往上甩的话先播上抛姿态（爪子收起、耳朵尾巴向下飘），
        // 过顶点后 fallTick 会切回下落
        if fallVY > 0 {
            play(.tossUp)
        }
    }

    private func fallTick() {
        guard let window, let screen = window.screen ?? NSScreen.main else {
            stopFallPhysics()
            play(.land)
            return
        }
        let visible = screen.visibleFrame
        let ground = visible.minY
        let minX = visible.minX
        let maxX = visible.maxX - window.frame.width
        let dt: CGFloat = 1.0 / 60.0

        fallVY = max(fallVY + Self.gravity * dt, Self.terminalVelocity)
        fallX += fallVX * dt
        fallY += fallVY * dt

        // 过顶点：上抛转下落
        if displayed == .tossUp, fallVY <= 0 {
            play(.fall)
        }

        // 撞侧边弹回来一半，插播「缩一下」，播完按当前速度接回
        if fallX < minX {
            fallX = minX; fallVX = -fallVX * 0.5
            play(.wallBumpLeft)
            log("撞到左边")
        }
        if fallX > maxX {
            fallX = maxX; fallVX = -fallVX * 0.5
            play(.wallBumpRight)
            log("撞到右边")
        }

        if fallY <= ground {
            // 触地：停物理，按冲击速度选轻落/重摔。
            // isFalling 还是 true，落地动画播完由 animationFinished 收尾
            let impact = abs(fallVY)
            fallY = ground
            window.setFrameOrigin(NSPoint(x: fallX.rounded(), y: fallY.rounded()))
            stopFallPhysics()
            if impact >= 720 {
                play(.hardLand)
                log("摔了个结实（冲击 \(Int(impact))pt/s），晕了两拍")
            } else {
                play(.land)
            }
            onDragEnd?()   // 落定的位置才值得记住
            return
        }

        window.setFrameOrigin(NSPoint(x: fallX.rounded(), y: fallY.rounded()))
    }

    private func stopFallPhysics() {
        fallTimer?.invalidate()
        fallTimer = nil
    }

    // MARK: - 夜间作息

    private func isNightNow() -> Bool {
        let h = Calendar.current.component(.hour, from: Date())
        return h >= Self.nightStartHour || h < Self.nightEndHour
    }

    /// 每分钟查一次表：夜里没睡就哄睡，天亮了还在睡（且是夜里睡下的）
    /// 就自己起床、起来挥手问早。
    private func nightTick() {
        guard nightModeEnabled else { return }

        if isNightNow() {
            guard !isSleeping, !isDragging, !isFalling, !isHovering,
                  !isWakingUp, walkTimer == nil else { return }
            play(.sleepLying)
            sleptAtNight = true
            log("夜深了（\(Self.nightStartHour):00–\(Self.nightEndHour):00），jjopoo 去睡了")
        } else if isSleeping, sleptAtNight, displayed == .sleepLying {
            sleptAtNight = false
            pendingWaveAfterWake = true
            wakeIfSleeping()
            log("天亮了，起床")
        }
    }

    // MARK: - 休息提醒

    private func armBreakTimer() {
        breakTimer?.invalidate()
        breakTimer = nil
        guard breakIntervalMinutes > 0 else { return }
        let t = Timer(timeInterval: TimeInterval(breakIntervalMinutes) * 60,
                      repeats: true) { [weak self] _ in
            self?.breakTick()
        }
        RunLoop.main.add(t, forMode: .common)
        breakTimer = t
    }

    /// 到点提醒休息：走到当前屏幕中间挥手。撞上拖拽/掉落这类瞬态就
    /// 跳过这一轮（下个整间隔再提醒，不追补）。
    private func breakTick() {
        guard !isDragging, !isFalling, !isWakingUp else { return }

        if isSleeping {
            // 睡着就叫醒自己来提醒——躺着的起身后挥手，站着打盹的直接挥
            pendingWaveAfterWake = true
            if !wakeIfSleeping() {
                pendingWaveAfterWake = false
                play(.wave)
            }
            log("该休息啦（自己也睡着了，赶紧爬起来提醒）")
            return
        }

        if isHovering {
            // 鼠标就在身上，人肯定在——原地挥手就行
            play(.wave)
            log("该休息啦")
            return
        }

        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let centerX = screen.visibleFrame.midX - window.frame.width / 2
        if abs(window.frame.origin.x - centerX) < 40 {
            play(.wave)
            log("该休息啦")
            return
        }

        // 走去屏幕中间——休息提醒是散步机制下线后唯一保留的走动场景，
        // 事出有因的移动，不算乱跑
        reminderStroll = true
        walkTargetX = centerX
        play(centerX < window.frame.origin.x ? .moveLeft : .moveRight)
        startWalkTimer()
        restartIdleTimer()
        log("该休息啦，走去屏幕中间提醒你")
    }

    // MARK: - 供栖息控制器调用

    /// 从半空掉回地面（带重力，无初速度）。已经贴地就什么都不做。
    func dropToGround() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        guard window.frame.origin.y > screen.visibleFrame.minY + 1 else { return }
        guard !isDragging, !isFalling else { return }
        isFalling = true
        dragSamples.removeAll()
        play(.fall)
        startFallPhysics()
    }

    // MARK: - 鼠标交互

    /// frameSurface 铺满整个 bounds，会把鼠标事件截走，导致 PetView 的
    /// tracking area 立刻收到 mouseExited（表现为 hover 疯狂闪烁）。
    /// 让所有子视图都不参与命中测试，事件统一由 PetView 处理。
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit == nil ? nil : self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isDragging, !isFalling else { return }
        isHovering = true
        resetFidgetBudget()
        // 正在起身就让它把动画播完，播完会自己接上 look
        if wakeIfSleeping() { return }
        play(.look)   // 溜达途中被摸到也会停下来看你——play() 里的不变量停腿
        updateLookDirection()
        startLookEarWiggle()
        restartIdleTimer()
    }

    /// 鼠标在身上移动时持续更新视线方向。
    override func mouseMoved(with event: NSEvent) {
        guard isHovering, !isDragging, !isFalling else { return }

        // 摸到手：挥手回应。边沿触发——挥完后鼠标停在手上不会连环挥，
        // 移出手掌区再进来才算下一次。只在正常注视状态下触发，
        // 不打断 clicked/打盹等其他动作。
        let nearPaw = mouseNearPaw()
        if nearPaw, !mouseInPawZone, displayed == .look,
           CACurrentMediaTime() - lastPawWave > 3 {
            mouseInPawZone = true
            lastPawWave = CACurrentMediaTime()
            play(.wave)
            restartIdleTimer()
            log("被摸到手，挥手回应")
            return
        }
        mouseInPawZone = nearPaw

        updateLookDirection()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        mouseInPawZone = false
        // 正在起身：让它把动画播完，onFinish 看到 isHovering == false
        // 自己会回常驻动作。这里再 play(restingPose) 会被 play() 守卫的
        // restingPose 例外放行（那是给菜单用的），把起身剪成瞬移——
        // 「鼠标扫过去，睡着的宠物瞬间站直」就是这么来的。
        guard !isDragging, !isFalling, !isWakingUp else { return }
        play(restingPose)
        restartIdleTimer()
    }

    /// 应用是 .accessory，窗口永远不是活跃窗口。
    /// 不返回 true 的话，第一次点击只会被用来激活窗口、不会传到宠物身上，
    /// 表现为「点第一下没反应」。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// 按下时**不叫醒**。叫醒统一放在 mouseUp / mouseDragged 里——
    /// 在这里叫醒的话，起身动画会立刻被同一次点击的 mouseUp 打断
    /// （那时 isSleeping 已经是 false，走的是普通 clicked 分支）。
    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }

        let now = NSEvent.mouseLocation

        if !isDragging {
            isDragging = true
            isFalling = false
            // 半空中被重新抓住：物理归拖拽接管
            stopFallPhysics()
            // 睡着时被直接拎起来：没有起身过程，drag-ear 会接管画面
            isSleeping = false
            isWakingUp = false
            idleTimer?.invalidate()
            dragSamples.removeAll()
            play(.dragEar)

            // 按下点在耳朵附近 → 吸附耳尖（拎耳朵）；
            // 按在别处 → 就地抓取，按哪儿抓哪儿，不移位。
            //
            // 注意：window.frame.size 不一定等于 AppDelegate.petSize——
            // frameSurface 的固有尺寸（素材 192×208）抗压缩优先级 750 高于
            // 窗口保持尺寸的 500，Auto Layout 会把窗口撑到图片原始尺寸。
            // 所以这里所有换算都用窗口**实际**尺寸，别用 petSize。
            let origin = window.frame.origin
            let pressInWindow = NSPoint(x: now.x - origin.x, y: now.y - origin.y)
            let anchor = Asset.dragAnchorOffset(in: window.frame.size)
            let radius = Self.earGrabRadiusInPixels
                       * (window.frame.size.width / Asset.cellSize.width)
            dragUsesAnchor = hypot(pressInWindow.x - anchor.x,
                                   pressInWindow.y - anchor.y) <= radius

            if dragUsesAnchor {
                // 把耳尖挪到鼠标下面。直接 setFrameOrigin 会瞬移，
                // 看起来像宠物"跳"了一下，所以用 0.12s 动画补上这段位移。
                // 动画期间后续的 mouseDragged 照常跟手——setFrameOrigin 会
                // 覆盖动画的中间值，不会打架。
                let target = anchoredOrigin(for: now, in: window.frame.size)
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.12
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    window.animator().setFrameOrigin(target)
                }
            } else {
                // 记住按下点相对窗口的偏移，之后一直保持——没有位移要补，
                // 也就不需要动画。
                dragGrabOffset = pressInWindow
            }
            return
        }

        if dragUsesAnchor {
            // 拎着耳朵时窗口位置完全由鼠标决定，不再用按下时的偏移量——
            // 那是"整只跟着飘"的算法，锚点模式下用不上。
            window.setFrameOrigin(anchoredOrigin(for: now, in: window.frame.size))
        } else {
            window.setFrameOrigin(NSPoint(x: now.x - dragGrabOffset.x,
                                          y: now.y - dragGrabOffset.y))
        }

        // 记录轨迹，松手时用最后 ~0.1s 估计抛掷初速度
        dragSamples.append((CACurrentMediaTime(), now))
        if dragSamples.count > 8 { dragSamples.removeFirst() }
    }

    /// 让耳尖落在指定屏幕坐标时，窗口原点该在哪。
    private func anchoredOrigin(for mouse: NSPoint, in size: NSSize) -> NSPoint {
        let anchor = Asset.dragAnchorOffset(in: size)
        return NSPoint(x: mouse.x - anchor.x, y: mouse.y - anchor.y)
    }

    override func mouseUp(with event: NSEvent) {
        resetFidgetBudget()

        if isDragging {
            isDragging = false
            // 松手 → 带着出手速度掉到屏幕底 → 落地。
            // 贴地松手时 startFallPhysics 不启动，退回原地跌落的老路径。
            isFalling = true
            play(.fall)
            startFallPhysics()
            onDragEnd?()
            return
        }

        // 没拖动 = 单纯点击
        // 正在起身就先把起身播完，这一下点击不再额外触发反应
        if wakeIfSleeping() { return }
        // simple-motion 素材包没有 jump，双击改成挥手——是这套素材里
        // 唯一比 clicked 更"大"的一次性反应，用来区分单击和双击。
        play(event.clickCount >= 2 ? .wave : .clicked)
        restartIdleTimer()
    }

    // MARK: - 占位

    /// 找不到素材时画个粉色圆点，保证窗口位置可见、方便调试。
    private func showPlaceholder() {
        currentPlayer?.stop()
        currentPlayer = nil

        let size = NSSize(width: 120, height: 120)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.systemPink.withAlphaComponent(0.85).setFill()
        NSBezierPath(ovalIn: NSRect(origin: .zero, size: size)).fill()
        image.unlockFocus()
        frameSurface.show(image)
    }

    /// 用 stderr 输出，因为 .app 方式启动时 stdout 会被缓冲、看不到。
    private func log(_ message: String) {
        FileHandle.standardError.write(Data("[JjopooPet] \(message)\n".utf8))
    }

    deinit {
        idleTimer?.invalidate()
        wanderTimer?.invalidate()
        walkTimer?.invalidate()
        glanceTimer?.invalidate()
        napTimer?.invalidate()
        fallTimer?.invalidate()
        nightTimer?.invalidate()
        breakTimer?.invalidate()
        lookEarTimer?.invalidate()
    }
}
