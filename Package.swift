// swift-tools-version:6.0
import PackageDescription

let ts = "ThirdParty/tree-sitter/"
func grammar(_ name: String, _ dir: String) -> Target {
    .target(name: name, dependencies: ["TreeSitter"], path: ts + dir,
            exclude: ["queries"], sources: ["src/parser.c"] + (dir == "javascript" || dir == "rust" ? ["src/scanner.c"] : []),
            publicHeadersPath: "include", cSettings: [.headerSearchPath("src"), .unsafeFlags(["-w"])])
}

let package = Package(
    name: "lide",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "TreeSitter", path: ts + "core", sources: ["src/lib.c"], publicHeadersPath: "include",
                cSettings: [.headerSearchPath("src"), .define("_POSIX_C_SOURCE", to: "200112L"),
                            .define("_DEFAULT_SOURCE"), .define("_DARWIN_C_SOURCE")]),
        grammar("TreeSitterGo", "go"),
        grammar("TreeSitterRust", "rust"),
        grammar("TreeSitterJavaScript", "javascript"),
        // typescript + tsx share ../common/scanner.h, so keep the repo layout
        .target(name: "TreeSitterTypeScript", dependencies: ["TreeSitter"], path: ts + "typescript/typescript",
                sources: ["src/parser.c", "src/scanner.c"], publicHeadersPath: "include",
                cSettings: [.headerSearchPath("src"), .unsafeFlags(["-w"])]),
        .target(name: "TreeSitterTSX", dependencies: ["TreeSitter"], path: ts + "typescript/tsx",
                sources: ["src/parser.c", "src/scanner.c"], publicHeadersPath: "include",
                cSettings: [.headerSearchPath("src"), .unsafeFlags(["-w"])]),
        .executableTarget(name: "lide", dependencies: [
            "TreeSitter", "TreeSitterGo", "TreeSitterRust", "TreeSitterJavaScript", "TreeSitterTypeScript", "TreeSitterTSX",
        ]),
    ],
    swiftLanguageModes: [.v5]
)
