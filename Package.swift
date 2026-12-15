// swift-tools-version:6.0
import PackageDescription

let ts = "ThirdParty/tree-sitter/"
func grammar(_ name: String, _ dir: String, scanner: Bool = true) -> Target {
    .target(name: name, dependencies: ["TreeSitter"], path: ts + dir,
            exclude: ["queries"], sources: ["src/parser.c"] + (scanner ? ["src/scanner.c"] : []),
            publicHeadersPath: "include", cSettings: [.headerSearchPath("src"), .unsafeFlags(["-w"])])
}

let package = Package(
    name: "lide",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "TreeSitter", path: ts + "core", sources: ["src/lib.c"], publicHeadersPath: "include",
                cSettings: [.headerSearchPath("src"), .define("_POSIX_C_SOURCE", to: "200112L"),
                            .define("_DEFAULT_SOURCE"), .define("_DARWIN_C_SOURCE")]),
        grammar("TreeSitterGo", "go", scanner: false),
        grammar("TreeSitterRust", "rust"),
        grammar("TreeSitterJavaScript", "javascript"),
        grammar("TreeSitterPython", "python"),
        grammar("TreeSitterJSON", "json", scanner: false),
        grammar("TreeSitterBash", "bash"),
        grammar("TreeSitterJava", "java", scanner: false),
        grammar("TreeSitterRuby", "ruby"),
        grammar("TreeSitterYAML", "yaml"),
        grammar("TreeSitterLua", "lua"),
        grammar("TreeSitterZig", "zig", scanner: false),
        grammar("TreeSitterSwift", "swift"),
        grammar("TreeSitterSolidity", "solidity", scanner: false),
        // typescript + tsx share ../common/scanner.h, so keep the repo layout
        .target(name: "TreeSitterTypeScript", dependencies: ["TreeSitter"], path: ts + "typescript/typescript",
                sources: ["src/parser.c", "src/scanner.c"], publicHeadersPath: "include",
                cSettings: [.headerSearchPath("src"), .unsafeFlags(["-w"])]),
        .target(name: "TreeSitterTSX", dependencies: ["TreeSitter"], path: ts + "typescript/tsx",
                sources: ["src/parser.c", "src/scanner.c"], publicHeadersPath: "include",
                cSettings: [.headerSearchPath("src"), .unsafeFlags(["-w"])]),
        .target(name: "YYJSON", path: "ThirdParty/yyjson", exclude: ["LICENSE", "SOURCES.md", "SHA256SUMS"], sources: ["src/yyjson.c"],
                publicHeadersPath: "include", cSettings: [.headerSearchPath("include"),
                                                          .define("YYJSON_DISABLE_WRITER", to: "1"), .define("YYJSON_DISABLE_UTILS", to: "1")]),
        .executableTarget(name: "lide", dependencies: [
            "TreeSitter", "TreeSitterGo", "TreeSitterRust", "TreeSitterJavaScript", "TreeSitterTypeScript", "TreeSitterTSX",
            "YYJSON", "TreeSitterPython", "TreeSitterJSON", "TreeSitterBash", "TreeSitterJava", "TreeSitterRuby", "TreeSitterYAML", "TreeSitterLua", "TreeSitterZig", "TreeSitterSwift", "TreeSitterSolidity",
        ]),
    ],
    swiftLanguageModes: [.v5]
)
