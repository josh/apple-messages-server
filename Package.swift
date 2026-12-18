// swift-tools-version: 5.9

import Foundation
import PackageDescription

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let package = Package(
  name: "apple-messages-server",
  platforms: [.macOS("15.0")],
  products: [.executable(name: "apple-messages-server", targets: ["MessagesServer"])],
  dependencies: [
    .package(url: "https://github.com/GraphQLSwift/GraphQL.git", exact: "4.4.0"),
    .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "1.0.0"),
    .package(url: "https://github.com/apple/swift-nio.git", exact: "2.106.1"),
    .package(url: "https://github.com/apple/swift-log.git", exact: "1.18.0"),
  ],
  targets: [
    .systemLibrary(name: "CSQLite"),
    .executableTarget(
      name: "MessagesServer",
      dependencies: [
        "CSQLite",
        .product(name: "GraphQL", package: "GraphQL"),
        .product(name: "MCP", package: "swift-sdk"),
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "NIOHTTP1", package: "swift-nio"),
        .product(name: "Logging", package: "swift-log"),
      ],
      linkerSettings: [
        .unsafeFlags([
          "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist", "-Xlinker",
          root + "/Info.plist",
        ])
      ]),
  ]
)
