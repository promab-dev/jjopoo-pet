# JjopooPet

macOS 桌面宠物应用（Swift + AppKit），最低支持 macOS 14.0。

## 运行

```bash
./JjopooPet/run.sh              # debug 构建并运行
./JjopooPet/run.sh release      # release 构建并运行
```

退出应用：**右键宠物 → 退出 jjopoo**，或者命令行：

```bash
pkill -x JjopooPet
```

> 没有 Dock 图标，也不在 Cmd+Tab 里，所以只有这两种退出方式。

## 怎么玩

| 操作 | 反应 |
|---|---|
| 单击 | 被戳一下（眯眼笑） |
| 双击 | 挥手打招呼 |
| 鼠标悬停 | 转头看着你，8 个方向跟着鼠标，盯久了耳朵会轻轻抖 |
| 摸摸手 | 鼠标滑到它手边，它会挥手回应（3 秒内不重复） |
| 拖拽 | 揪着耳朵拎起来；甩出去会飞——上抛有专属姿态，撞墙会缩一下，摔狠了会压扁反弹再晕两拍 |
| 发呆一会儿 | 自己找事做：散步、东张西望、站着打盹，折腾 1–3 次；碰它一下就停 |
| 放着不管 20 秒 | 慢慢趴下蜷成一团睡着，之后轻轻呼吸；一碰它会撑起来站直 |
| 右键 | 换个动作 / 回到屏幕底部 / 各项设置 / 退出 |
| 菜单栏图标 | 同右键菜单（刘海机菜单栏挤满时可能被藏进刘海，用右键菜单即可） |
| 深夜 23:00 后 | 自己去睡觉，早上 7 点后自己起床挥手问早（可在菜单关掉） |
| 每工作 45 分钟 | 走到屏幕中间挥手提醒休息（间隔可调/可关） |
| 站在窗口上 | 菜单开启后站到最前窗口的标题栏上跟着走（需辅助功能权限） |

启动时会先挥手打个招呼。

## 项目结构

```
desktop-pet/
├── README.md              # 就是本文件
├── assets/                # 👈 素材
│   ├── frames/<动作>/NN.png    # 唯一参与构建的素材（11 组 / 128 帧）
│   ├── animation-manifest.json # 帧时长 / 循环 / 锚点，素材作者提供
│   └── _pack/             # 素材包其余部分，不参与构建
│                          # （frames-1x/atlases/previews/canonical-master/qa-report）
└── JjopooPet/             # 代码
    ├── Package.swift      # SPM 配置，platforms 指定 macOS 14
    ├── Info.plist         # LSUIElement=true → 无 Dock 图标
    ├── run.sh             # 同步素材 + 构建 + 打包 .app + 启动
    └── Sources/JjopooPet/
        ├── main.swift         # 入口，设置 .accessory 激活策略
        ├── AppDelegate.swift  # 创建窗口、摆位、右键菜单
        ├── PetWindow.swift    # 无边框 / 透明 / 置顶窗口
        ├── PetView.swift      # 交互状态机
        ├── FramePlayer.swift  # PNG 序列帧播放器
        ├── Assets.swift       # 动作定义和帧时长（当前接了 11 组里的 10 组）
        └── Resources/         # ⚠️ 自动生成，别手动改
```

### 关于 assets/ 和 Resources/

SPM 要求资源必须在 target 的源码目录里，`Bundle.module` 才找得到。
所以 `run.sh` 会在每次构建时把 `assets/` 同步到
`Sources/JjopooPet/Resources/`。

**你只需要维护 `assets/`**，`Resources/` 是自动生成的，已经加进
`.gitignore` 了。

## 换素材

素材是 PNG 序列帧，按动作分目录放在 `assets/frames/<动作名>/NN.png`，
单帧 192×208 像素、透明背景。改完重新运行 `./JjopooPet/run.sh` 即可。

`run.sh` 同步时会把 `frames/idle/00.png` 重命名成 `idle_00.png`——
SPM 会压平子目录，不加前缀的话 11 个动作的 `00.png` 会互相覆盖。

**帧时长不在运行时读 manifest**，内嵌在 `Assets.swift` 的
`Asset.durations` 里。换素材时对照 `animation-manifest.json` 一起改。

某个动作素材缺失不会崩，会回退到别的动作或占位图形，并在 stderr 打印警告。

## 几个可以调的参数

| 想改什么 | 改哪里 |
|---|---|
| 宠物大小 | `AppDelegate.petSize` |
| 离 Dock 的距离 | `AppDelegate.bottomMargin`（0 = 紧贴 Dock） |
| 置顶层级 | `PetWindow.level`（`.statusBar` / `.floating` / `.screenSaver`） |
| 点击穿透 | `PetWindow.ignoresMouseEvents = true` |

## 开发说明

- 用 SPM 而不是 Xcode 工程，所以只装了 Command Line Tools 也能构建。
- `run.sh` 会打成标准 `.app`，因为 `LSUIElement` 和 `Bundle.module`
  都需要真正的 bundle 结构才能生效。
- 窗口摆位用 `screen.visibleFrame`，会自动避开 Dock 和菜单栏；
  换分辨率或插拔显示器时会自动重新摆位。

### 调试输出

`.app` 方式启动时 stdout 会被缓冲，`print` 看不到输出。
要打日志请用 stderr：

```swift
FileHandle.standardError.write(Data("消息\n".utf8))
```

然后直接跑可执行文件（注意这样会出现 Dock 图标，仅供调试）：

```bash
./JjopooPet/build/JjopooPet.app/Contents/MacOS/JjopooPet
```

### 已知限制

- **.app 是临时签名**（`codesign --sign -`），只能本机运行。
  要分发得配开发者证书和公证。
- 位置会被记住（存 UserDefaults），但如果换了显示器配置导致原位置
  不在屏幕上了，会回退到屏幕底部居中。
- 应用图标：`assets/appIcon.png`（贴纸风 jjopoo 头像），构建时自动
  转成 icns 打进包。源图在 `assets/_pack/appIcon-source.png`。
