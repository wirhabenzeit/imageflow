import Foundation
import ImageFlowTemplateBundles

/// The modules the app gives every template: they read what the page has put on `globalThis`.
enum HostModules {
    // Both lists are the bundler's (src/runtime-exports.ts and React's own exports), in its order: they are part of every
    // bundle. tests/mac-template-compiler.test.ts compares them.
    static let runtimeExports = [
        "defineTemplate", "spreadFor", "p", "mm", "pt", "inch", "printFormat", "Spread", "Page", "PhotoBox", "MarkdownBox", "Element", "asset", "file",
        "geometry", "box", "issue", "capabilities", "RenderedImage", "FormattedText", "plainText", "Choice", "fonts", "memoize",
    ]
    static let reactExports = [
        "Activity", "Children", "Component", "Fragment", "Profiler", "PureComponent", "StrictMode", "Suspense",
        "__CLIENT_INTERNALS_DO_NOT_USE_OR_WARN_USERS_THEY_CANNOT_UPGRADE", "__COMPILER_RUNTIME", "act", "cache", "cacheSignal",
        "captureOwnerStack", "cloneElement", "createContext", "createElement", "createRef", "forwardRef", "isValidElement", "lazy", "memo",
        "startTransition", "unstable_useCacheRefresh", "use", "useActionState", "useCallback", "useContext", "useDebugValue",
        "useDeferredValue", "useEffect", "useEffectEvent", "useId", "useImperativeHandle", "useInsertionEffect", "useLayoutEffect",
        "useMemo", "useOptimistic", "useReducer", "useRef", "useState", "useSyncExternalStore", "useTransition", "version",
    ]

    /// `imageflow` as one template file imports it; the file follows. Its `RenderedImage` names the file (`pictureScopes`).
    static let scopedPrefix = "imageflow?"

    /// What the modules hold, for `TemplateCompiler.fingerprint`.
    static var all: [String] { ["imageflow", scopedPrefix, "react", "react/jsx-runtime"].map { source($0)! } }

    static func source(_ name: String) -> String? {
        switch name {
        case "imageflow": return "export const { " + runtimeExports.joined(separator: ", ") + " } = globalThis.ImageFlowRuntime;"
        case "react": return "export default globalThis.ImageFlowReact; export const { " + reactExports.joined(separator: ", ") + " } = globalThis.ImageFlowReact;"
        case "react/jsx-runtime": return "export const { jsx, jsxs, Fragment } = globalThis.ImageFlowJSX;"
        case _ where name.hasPrefix(scopedPrefix):
            return "export const { " + runtimeExports.filter { $0 != "RenderedImage" }.joined(separator: ", ") + " } = globalThis.ImageFlowRuntime;\n"
                + "const placed = globalThis.ImageFlowRuntime.RenderedImage;\n"
                + "export const RenderedImage = (props) => globalThis.ImageFlowReact.createElement(placed, { ...props, pictureModule: "
                + javaScriptString(String(name.dropFirst(scopedPrefix.count))) + " });\n"
        default: return nil
        }
    }
}

/// `JSON.stringify` of a string.
func javaScriptString(_ text: String) -> String {
    var out = "\""
    for scalar in text.unicodeScalars {
        switch scalar {
        case "\"": out += "\\\""
        case "\\": out += "\\\\"
        case "\u{8}": out += "\\b"
        case "\u{C}": out += "\\f"
        case "\n": out += "\\n"
        case "\r": out += "\\r"
        case "\t": out += "\\t"
        case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
        default: out.unicodeScalars.append(scalar)
        }
    }
    return out + "\""
}
