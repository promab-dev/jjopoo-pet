// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "JjopooPet",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .executableTarget(
            name: "JjopooPet",
            path: "Sources/JjopooPet",
            // 整个 Resources 目录都打进 bundle。
            // 目录内容由 run.sh 从 ../assets/ 同步过来，不要手动改。
            resources: [
                .process("Resources")
            ]
        )
    ]
)
