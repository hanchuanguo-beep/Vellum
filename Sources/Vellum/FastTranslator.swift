import CoreServices
import Foundation
import NaturalLanguage
#if canImport(Translation)
import Translation
#endif

enum FastTranslateFailure: Error, LocalizedError, Sendable {
    case emptyInput
    case networkUnavailable
    case badResponse

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "没有可翻译的文字。"
        case .networkUnavailable:
            return "暂时连不上翻译服务，请检查网络，或点右上角用 AI 解释。"
        case .badResponse:
            return "翻译服务没有返回有效内容。"
        }
    }
}

struct TranslationTarget: Equatable, Sendable {
    /// Target code used by Google translate_a/t (`zh-CN`, `en`, `ja`).
    let googleCode: String
    /// Target code used by Volcengine (`zh`, `en`, `ja`).
    let volcCode: String
    /// BCP-47 identifier used by Apple's Translation framework (`zh-Hans`, `en`, `ja`).
    let appleIdentifier: String
}

/// Instant, key-free translation engine completely decoupled from AI CLI models.
/// Priority:
/// 1. In-memory cache (0 ms)
/// 2. Apple on-device Translation framework when language pack is already installed (~30 ms offline)
/// 3. Prewarmed HTTP/2 lightweight translator (clients5 primary, Volcengine hedged fallback, ~250 ms warm)
/// 4. Offline macOS System Dictionary fallback for single words when network is unavailable (~1 ms)
actor FastTranslator {
    static let shared = FastTranslator()

    private let session: URLSession
    private var cache: [String: String] = [:]
    private var cacheOrder: [String] = []
    private let maxCacheEntries = 200
    private var lastWarmAttempt: Date = .distantPast
    private var isWarming = false

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.httpMaximumConnectionsPerHost = 4
            config.timeoutIntervalForRequest = 6
            config.timeoutIntervalForResource = 8
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: config)
        }
    }

    /// Warms or refreshes the TLS + HTTP/2 socket using a zero-payload HEAD /generate_204
    /// (never sends user text) so clicking Translate hits a hot connection in ~250 ms.
    func prewarm() {
        let now = Date()
        guard !isWarming, now.timeIntervalSince(lastWarmAttempt) >= 30 else { return }
        lastWarmAttempt = now
        isWarming = true
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.sendWarmHead()
        }
    }

    private func sendWarmHead() async {
        defer { isWarming = false }
        guard let url = URL(string: "https://clients5.google.com/generate_204") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 3
        if #available(macOS 11.3, *) { req.assumesHTTP3Capable = false }
        _ = try? await session.data(for: req)
    }

    func translate(_ text: String, preferredTarget: String) async throws -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw FastTranslateFailure.emptyInput }

        let detected = Self.detectLanguage(for: clean)
        let target = Self.resolveTarget(for: clean, detectedSource: detected, preferredTarget: preferredTarget)
        let cacheKey = "\(target.googleCode)\u{0}\(clean)"
        if let hit = cache[cacheKey] {
            return hit
        }

        // 1. Apple on-device neural translation when already installed (zero popups, ~30 ms offline).
        if let local = await translateWithInstalledApplePack(clean, source: detected, target: target) {
            storeCache(local, for: cacheKey)
            return local
        }

        // 2. Fast online translation with hedged fallback so China / non-proxy / proxy networks all stay fast.
        do {
            let remote = try await translateOnline(clean, target: target)
            storeCache(remote, for: cacheKey)
            return remote
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // 3. Offline local dictionary fallback for single words or short English/Chinese terms.
            if let dict = Self.lookupLocalDictionary(clean) {
                storeCache(dict, for: cacheKey)
                return dict
            }
            throw FastTranslateFailure.networkUnavailable
        }
    }

    private func storeCache(_ value: String, for key: String) {
        if cache[key] == nil {
            cacheOrder.append(key)
            if cacheOrder.count > maxCacheEntries {
                let oldest = cacheOrder.removeFirst()
                cache.removeValue(forKey: oldest)
            }
        }
        cache[key] = value
    }

    // MARK: - Language detection & smart target resolution

    static func detectLanguage(for text: String) -> String {
        var cjk = 0
        var kana = 0
        var latin = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                cjk += 1
            } else if (0x3040...0x30FF).contains(v) {
                kana += 1
            } else if (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) {
                latin += 1
            }
        }
        if kana >= 2 || (kana > 0 && kana >= cjk / 2) {
            return "ja"
        }
        if cjk > 0 && latin == 0 {
            return "zh-Hans"
        }
        if latin > 0 && cjk == 0 && kana == 0 {
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(text)
            if let dominant = recognizer.dominantLanguage,
               let confidence = recognizer.languageHypotheses(withMaximum: 1)[dominant],
               confidence > 0.75 {
                let code = dominant.rawValue
                if code.hasPrefix("en") { return "en" }
                return code
            }
            return "en"
        }
        // Mixed text: treat as Chinese only if overwhelmingly CJK (>75% of letter-like scalars).
        let total = cjk + kana + latin
        if total > 0, Double(cjk) / Double(total) >= 0.75 {
            return "zh-Hans"
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        if let dominant = recognizer.dominantLanguage {
            let raw = dominant.rawValue
            if raw.hasPrefix("zh") { return "zh-Hans" }
            if raw.hasPrefix("ja") { return "ja" }
            if raw.hasPrefix("en") { return "en" }
            return raw
        }
        return cjk > latin ? "zh-Hans" : "en"
    }

    static func resolveTarget(for text: String, detectedSource: String? = nil, preferredTarget: String) -> TranslationTarget {
        let source = detectedSource ?? detectLanguage(for: text)
        let preferred = target(for: preferredTarget)
        // Auto-flip only when input is already in the preferred target language so clicking
        // "Translate" on a Chinese sentence when target is Chinese still yields English.
        if preferred.appleIdentifier == "zh-Hans", source.hasPrefix("zh") {
            return target(for: "English")
        }
        if preferred.appleIdentifier == "en", source.hasPrefix("en") {
            return target(for: "中文")
        }
        if preferred.appleIdentifier == "ja", source.hasPrefix("ja") {
            return target(for: "中文")
        }
        return preferred
    }

    static func target(for label: String) -> TranslationTarget {
        switch label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "english", "en":
            return TranslationTarget(googleCode: "en", volcCode: "en", appleIdentifier: "en")
        case "日本語", "japanese", "ja":
            return TranslationTarget(googleCode: "ja", volcCode: "ja", appleIdentifier: "ja")
        default:
            return TranslationTarget(googleCode: "zh-CN", volcCode: "zh", appleIdentifier: "zh-Hans")
        }
    }

    // MARK: - Layer 1: Apple Native On-Device Translation (macOS 15+/26+)

    private func translateWithInstalledApplePack(
        _ text: String,
        source: String,
        target: TranslationTarget
    ) async -> String? {
        #if canImport(Translation)
        if #available(macOS 26.0, *) {
            let sourceLang = Locale.Language(identifier: source)
            let targetLang = Locale.Language(identifier: target.appleIdentifier)
            let availability = LanguageAvailability()
            let status = await availability.status(from: sourceLang, to: targetLang)
            guard status == .installed else { return nil }
            let session: TranslationSession
            if #available(macOS 26.4, *) {
                session = TranslationSession(installedSource: sourceLang, target: targetLang, preferredStrategy: .lowLatency)
            } else {
                session = TranslationSession(installedSource: sourceLang, target: targetLang)
            }
            guard let response = try? await session.translate(text) else { return nil }
            let result = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
            return result.isEmpty ? nil : result
        }
        #endif
        return nil
    }

    // MARK: - Layer 2: Prewarmed Fast HTTP Translation (clients5 + Volcengine hedged fallback)

    private func translateOnline(_ text: String, target: TranslationTarget) async throws -> String {
        try await withThrowingTaskGroup(of: String?.self) { group in
            group.addTask { [self] in
                try? await self.translateViaGoogle(text, targetCode: target.googleCode, timeout: 4.5)
            }
            // Hedged backup: only fires if primary hasn't answered within 700ms, so normal
            // ~250ms translations never send a second request, while blocked networks fail over fast.
            group.addTask { [self] in
                try? await Task.sleep(for: .milliseconds(700))
                try Task.checkCancellation()
                return try? await self.translateViaVolcengine(text, targetCode: target.volcCode, timeout: 5.0)
            }
            for try await candidate in group {
                if let result = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !result.isEmpty {
                    group.cancelAll()
                    return result
                }
            }
            try Task.checkCancellation()
            throw FastTranslateFailure.networkUnavailable
        }
    }

    private func translateViaGoogle(_ text: String, targetCode: String, timeout: TimeInterval) async throws -> String {
        var request: URLRequest
        if text.utf8.count <= 600 {
            var comps = URLComponents(string: "https://clients5.google.com/translate_a/t")!
            comps.queryItems = [
                URLQueryItem(name: "client", value: "dict-chrome-ex"),
                URLQueryItem(name: "sl", value: "auto"),
                URLQueryItem(name: "tl", value: targetCode),
                URLQueryItem(name: "q", value: text)
            ]
            guard let url = comps.url else { throw FastTranslateFailure.badResponse }
            request = URLRequest(url: url)
            request.httpMethod = "GET"
        } else {
            var comps = URLComponents(string: "https://clients5.google.com/translate_a/t")!
            comps.queryItems = [
                URLQueryItem(name: "client", value: "dict-chrome-ex"),
                URLQueryItem(name: "sl", value: "auto"),
                URLQueryItem(name: "tl", value: targetCode)
            ]
            guard let url = comps.url else { throw FastTranslateFailure.badResponse }
            request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            var bodyComps = URLComponents()
            bodyComps.queryItems = [URLQueryItem(name: "q", value: text)]
            request.httpBody = bodyComps.percentEncodedQuery?.data(using: .utf8)
        }
        request.timeoutInterval = timeout
        // Avoid HTTP/3 (QUIC) fallback stalls over local HTTP/SOCKS proxies.
        if #available(macOS 11.3, *) { request.assumesHTTP3Capable = false }
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        lastWarmAttempt = Date()
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw FastTranslateFailure.badResponse
        }
        guard let parsed = Self.parseGoogleResponse(data) else {
            throw FastTranslateFailure.badResponse
        }
        return parsed
    }

    private func translateViaVolcengine(_ text: String, targetCode: String, timeout: TimeInterval) async throws -> String {
        guard let url = URL(string: "https://translate.volcengine.com/crx/translate/v1") else {
            throw FastTranslateFailure.badResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        if #available(macOS 11.3, *) { request.assumesHTTP3Capable = false }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")
        let payload: [String: String] = [
            "source_language": "detect",
            "target_language": targetCode,
            "text": text
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        lastWarmAttempt = Date()
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw FastTranslateFailure.badResponse
        }
        guard let parsed = Self.parseVolcengineResponse(data) else {
            throw FastTranslateFailure.badResponse
        }
        return parsed
    }

    // MARK: - Response Parsers (testable)

    static func parseGoogleResponse(_ data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        // Format A (sl=auto): [["译文", "en"]] or [["段1", "en"], ["段2", "en"]]
        if let list = json as? [Any] {
            var pieces: [String] = []
            for item in list {
                if let pair = item as? [Any], let text = pair.first as? String, !text.isEmpty {
                    pieces.append(text)
                } else if let text = item as? String, !text.isEmpty {
                    pieces.append(text)
                }
            }
            let joined = pieces.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? nil : joined
        }
        if let dict = json as? [String: Any],
           let sentences = dict["sentences"] as? [[String: Any]] {
            let joined = sentences.compactMap { $0["trans"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    static func parseVolcengineResponse(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let translation = obj["translation"] as? String else { return nil }
        let trimmed = translation.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Layer 3: Offline macOS System Dictionary Fallback

    static func lookupLocalDictionary(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 48, !trimmed.contains("\n") else { return nil }
        let wordCount = trimmed.split(whereSeparator: \.isWhitespace).count
        guard wordCount <= 3 else { return nil }
        let cf = trimmed as CFString
        guard let raw = DCSCopyTextDefinition(nil, cf, CFRange(location: 0, length: CFStringGetLength(cf)))?.takeRetainedValue() as String? else {
            return nil
        }
        return cleanDictionaryEntry(raw)
    }

    static func cleanDictionaryEntry(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let collapsed = trimmed.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        if collapsed.count <= 220 { return collapsed }
        return String(collapsed.prefix(220)) + "…"
    }
}
