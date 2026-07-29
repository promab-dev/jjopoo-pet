import AppKit

/// 播放 PNG 序列帧动画。
///
/// 取代了原来的 GIFPlayer。素材从 GIF 换成 PNG 序列 + manifest 时长表之后，
/// 帧时长不再来自文件本身而是外部数据，顺带也解决了 GIF 的两个老问题：
/// 调色板只有 256 色（毛绒质感的渐变会出现色带），以及边缘只有 1-bit
/// 透明（放在深色桌面上会看到白色锯齿边）。
///
/// 除了「循环 / 播一次」，还支持播完整段后循环尾段——`sleep` 需要它。
final class FramePlayer {

    private let frames: [NSImage]
    private let durations: [TimeInterval]

    /// 播完整段后要反复循环的区间。nil = 不做尾段循环。
    private let loopSegment: ClosedRange<Int>?

    private var timer: Timer?
    private var index = 0

    /// 进入尾段循环后就不再触发 onFinish，也不再退出。
    private var inLoopSegment = false

    /// 正在倒放（醒来动画）。倒放到 0 帧就触发 onFinish。
    private var isReversing = false

    /// 正在收尾（finishCurrentCycle）：播到末帧就结束，**无视 loopSegment**。
    /// 没有它的话带尾段循环的动作（走路 2...6）永远收不了尾——
    /// advance 到末帧又跳回循环段，onFinish 永不触发，表现为
    /// 「收步永远收不完，原地踏步到天荒地老」。实测踩过。
    private var isFinishing = false

    /// 每帧回调，用来更新画面。
    var onFrame: ((NSImage) -> Void)?

    /// 非循环动作播完时回调一次。有尾段循环的动作不会触发。
    var onFinish: (() -> Void)?

    var frameCount: Int { frames.count }

    /// 当前显示到哪一帧。唤醒逻辑用它决定倒放起点——趴到一半被吵醒
    /// 就从半路倒回去，不要跳到蜷紧那帧再倒。
    var currentIndex: Int { index }

    private init(frames: [NSImage], durations: [TimeInterval], loopSegment: ClosedRange<Int>?) {
        self.frames = frames
        self.durations = durations
        self.loopSegment = loopSegment
    }

    /// 加载一个动作的全部帧。任何一帧缺失或解码失败都返回 nil——
    /// 半套素材播出来是残缺动画，不如直接当缺失处理走回退逻辑。
    static func load(_ asset: Asset) -> FramePlayer? {
        var images: [NSImage] = []
        images.reserveCapacity(asset.frameCount)

        for i in 0..<asset.frameCount {
            guard let url = asset.frameURL(i),
                  let image = NSImage(contentsOf: url)
            else { return nil }
            images.append(image)
        }

        guard !images.isEmpty else { return nil }

        // 时长表长度和帧数对不上时补齐，避免下标越界。
        // 正常不该发生，发生了说明 Assets.swift 和素材没同步。
        var durations = asset.durations
        if durations.count < images.count {
            durations += Array(repeating: 0.1, count: images.count - durations.count)
        }

        // 尾段区间必须落在实际帧数内，否则忽略
        let segment = asset.loopSegment.flatMap {
            $0.upperBound < images.count ? $0 : nil
        }

        return FramePlayer(frames: images, durations: durations, loopSegment: segment)
    }

    /// 取指定帧的静态画面。给 `look` 这种按方向选帧、不走时间轴的动作用。
    func frame(at index: Int) -> NSImage? {
        guard frames.indices.contains(index) else { return nil }
        return frames[index]
    }

    /// 显示单帧并停在那里，不启动计时器。
    func showFrame(at index: Int) {
        guard let image = frame(at: index) else { return }
        stop()
        self.index = index
        onFrame?(image)
    }

    /// 从头开始播放。
    /// - Parameter loops: true = 无限循环；false = 播一次后 onFinish
    ///   （若该动作定义了 loopSegment，则改为进入尾段循环，不触发 onFinish）
    func play(loops: Bool) {
        stop()
        index = 0
        inLoopSegment = false
        isReversing = false
        isFinishing = false
        guard !frames.isEmpty else { return }

        onFrame?(frames[0])

        guard frames.count > 1 else {
            if !loops && loopSegment == nil { onFinish?() }
            return
        }

        scheduleNext(loops: loops)
    }

    /// 从指定帧倒放到第 0 帧，播完触发 onFinish。
    ///
    /// `sleep-lying` 的醒来动画用它——把「趴下」的过程反过来播就是
    /// 「撑起来」，省掉一整组起身素材。倒放时每帧的时长用**该帧自己的**
    /// 时长（`durations[index]`），所以起身的节奏和趴下是对称的。
    func playReverse(from startIndex: Int) {
        stop()
        inLoopSegment = false
        guard !frames.isEmpty else { return }

        isReversing = true
        index = min(max(startIndex, 0), frames.count - 1)
        onFrame?(frames[index])

        guard index > 0 else {
            isReversing = false
            onFinish?()
            return
        }

        scheduleNext(loops: false)
    }

    /// 让正在循环的动作从当前帧自然播到末帧，然后触发 onFinish。
    ///
    /// move-left / move-right 停止时使用。若直接 stop() 再播 idle，
    /// 角色可能在抬脚帧瞬间站直；走完本轮则会经过素材里的收脚过渡帧
    /// （新版走路素材帧 7 回到近似 idle，衔接是无缝的）。
    /// 来自素材作者交付包的参考实现。
    func finishCurrentCycle() {
        timer?.invalidate()
        timer = nil
        isReversing = false
        inLoopSegment = false
        isFinishing = true

        guard !frames.isEmpty else {
            onFinish?()
            return
        }
        scheduleNext(loops: false)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        isReversing = false
        isFinishing = false
    }

    private func scheduleNext(loops: Bool) {
        let t = Timer(timeInterval: durations[index], repeats: false) { [weak self] _ in
            self?.advance(loops: loops)
        }
        // .common 模式，否则拖拽窗口时动画会卡住
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func advance(loops: Bool) {
        // 倒放：往回走，到 0 帧为止
        if isReversing {
            index -= 1
            if index <= 0 {
                index = 0
                onFrame?(frames[0])
                stop()              // 会把 isReversing 复位
                onFinish?()
                return
            }
            onFrame?(frames[index])
            scheduleNext(loops: false)
            return
        }

        index += 1

        // 已进入尾段循环：只在区间内绕圈，永不结束
        if inLoopSegment, let seg = loopSegment {
            if index > seg.upperBound { index = seg.lowerBound }
            onFrame?(frames[index])
            scheduleNext(loops: loops)
            return
        }

        if index >= frames.count {
            if loops, !isFinishing {
                index = 0
            } else if let seg = loopSegment, !isFinishing {
                // 整段播完 → 转入尾段循环（sleep 的呼吸 / 走路的步态）
                inLoopSegment = true
                index = seg.lowerBound
            } else {
                stop()
                onFinish?()
                return
            }
        }

        onFrame?(frames[index])
        scheduleNext(loops: loops)
    }

    deinit {
        timer?.invalidate()
    }
}
