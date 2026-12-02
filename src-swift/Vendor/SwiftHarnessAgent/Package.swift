// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "SwiftHarnessAgent",
    platforms: [
        .macOS(.v13),
        .iOS(.v17)
    ],
    products: [
        // Provider-agnostic LLM client layer. Use this directly if you only
        // want OpenAI / Anthropic API access without the agent runtime.
        .library(name: "SwiftAISDK", targets: ["SwiftAISDK"]),
        // Coding-agent runtime built on top of SwiftAISDK.
        .library(name: "SwiftHarnessAgent", targets: ["SwiftHarnessAgent"]),
    ],
    dependencies: [
        // SSE 解析改用内置 SSEParser（Internal/SSEBytes.swift），不再依赖
        // mattt/EventSource —— 那会把 swift-nio / async-http-client 整棵树拖进来。
    ],
    targets: [
        .target(
            name: "SwiftAISDK",
            path: "Sources/SwiftAISDK"
        ),
        .target(
            name: "SwiftHarnessAgent",
            dependencies: ["SwiftAISDK"],
            path: "Sources/SwiftHarnessAgent"
        )
    ]
)
