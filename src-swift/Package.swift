// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WorkbenchApp",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "WorkbenchApp", targets: ["WorkbenchApp"])
    ],
    dependencies: [
        // 执行助手运行时（vendored 本地包）：多步 agent loop、read/write/edit/bash 工具、
        // 沙箱策略、技能加载、子代理并行、上下文压缩 + SwiftAISDK 多后端 LLM 客户端层。
        .package(path: "Vendor/SwiftHarnessAgent")
    ],
    targets: [
        // 纯逻辑层：模型校验、领域计算、解析内核。只依赖 Foundation，
        // 不 import SwiftUI / UIKit / AppKit —— 可以被 Swift-Android 工具链编成 .so（JNI）、
        // 被 @_cdecl 编成 .dll（Windows P/Invoke），也为将来下沉 KMP commonMain 留好空间。
        .target(name: "CoreKit"),
        // 壳层：SwiftUI 界面、控件、导航、生命周期。只通过 CoreKit 拿数据与计算结果。
        .executableTarget(
            name: "WorkbenchApp",
            dependencies: [
                "CoreKit",
                .product(name: "SwiftHarnessAgent", package: "SwiftHarnessAgent")
            ]
        )
    ]
)
