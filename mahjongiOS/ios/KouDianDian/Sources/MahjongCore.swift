import Foundation
import JavaScriptCore

struct WaitDetail: Decodable, Identifiable {
    var code: Int
    var name: String
    var remaining: Int
    var baoTingEligible: Bool
    var canDianpao: Bool
    var canZimo: Bool
    var methodReason: String
    var patterns: [WinPattern]
    var id: Int { code }
}

struct WinPattern: Decodable, Identifiable {
    var id: String
    var kind: String
    var label: String
    var quadCount: Int
    var groups: [[Int]]
    var pair: [Int]?
    var detail: String
    var winUseText: String?
}

struct DiscardAdvice: Decodable, Identifiable {
    var tile: Int
    var shanten: Int
    var waits: [Int]
    var remainingCount: Int
    var tingWaits: [WaitDetail]
    var canBaoTing: Bool
    var deadTenpai: Bool
    var pointPotential: Int
    var dianpaoPointPotential: Int
    var highestWaitPoint: Int
    var id: Int { tile }
}

final class MahjongCore {
    private let context: JSContext

    init() throws {
        guard let url = Self.bundledCoreURL(),
              let source = try? String(contentsOf: url, encoding: .utf8),
              let context = JSContext() else {
            throw CoreError.unavailable
        }
        self.context = context
        context.exceptionHandler = { _, exception in
            NSLog("Mahjong JavaScript core error: %@", exception?.toString() ?? "unknown")
        }
        context.evaluateScript("var module = { exports: {} }; var exports = module.exports;")
        context.evaluateScript(source)
        context.evaluateScript("""
        function __mahjongCall(name, encodedArgs) {
          var fn = module.exports[name];
          if (typeof fn !== 'function') throw new Error('Unknown Mahjong core function: ' + name);
          return JSON.stringify(fn.apply(null, JSON.parse(encodedArgs)));
        }
        """)
        guard context.objectForKeyedSubscript("module")?.objectForKeyedSubscript("exports")?.isUndefined == false else {
            throw CoreError.unavailable
        }
    }

    static func bundledCoreURL() -> URL? {
        let bundles = [Bundle.main, Bundle(for: MahjongCore.self), Bundle(identifier: "com.fanxia5280.koudiandian")].compactMap { $0 }
        for bundle in bundles {
            if let url = bundle.url(forResource: "MahjongCore", withExtension: "js", subdirectory: "Core")
                    ?? bundle.url(forResource: "MahjongCore", withExtension: "js") {
                return url
            }
        }
        return nil
    }

    func name(of code: Int) -> String {
        context.evaluateScript("module.exports.nameOf(\(code))")?.toString() ?? ""
    }

    func waits(_ tiles: [Int], meldCount: Int) -> [WaitDetail] {
        invoke("findTingDetails", arguments: [tiles, meldCount]) ?? []
    }

    func shanten(_ tiles: [Int], meldCount: Int) -> Int {
        let result: Int? = invoke("shantenOf", arguments: [tiles, meldCount])
        return result ?? 99
    }

    func discardAdvice(_ tiles: [Int], visibleCounts: [Int], meldCount: Int) -> [DiscardAdvice] {
        let options: [String: Any] = ["visibleCounts": visibleCounts, "openMeldCount": meldCount]
        return invoke("suggestDiscard", arguments: [tiles, options]) ?? []
    }

    private func invoke<T: Decodable>(_ function: String, arguments: [Any]) -> T? {
        guard JSONSerialization.isValidJSONObject(arguments),
              let data = try? JSONSerialization.data(withJSONObject: arguments),
              let encoded = String(data: data, encoding: .utf8),
              let result = context.objectForKeyedSubscript("__mahjongCall")?.call(withArguments: [function, encoded])?.toString(),
              let resultData = result.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: resultData)
    }

    enum CoreError: Error { case unavailable }
}
