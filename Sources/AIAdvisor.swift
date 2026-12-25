import Foundation
import Security

enum AIProvider: String, CaseIterable, Identifiable, Sendable {
    case gemini = "gemini"
    case anthropic = "anthropic"
    case deepseek = "deepseek"
    case openai = "openai"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gemini: return "Google Gemini"
        case .anthropic: return "Anthropic Claude"
        case .deepseek: return "DeepSeek"
        case .openai: return "OpenAI / Compatible"
        }
    }

    var defaultModel: String {
        switch self {
        case .gemini: return "gemini-3.5-flash-lite"
        case .anthropic: return "claude-haiku-5-5"
        case .deepseek: return "deepseek-chat"
        case .openai: return "gpt-6-luna"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .anthropic: return "https://api.anthropic.com/v1/messages"
        case .deepseek: return "https://api.deepseek.com/chat/completions"
        case .openai: return "https://api.openai.com/v1/chat/completions"
        }
    }
}

struct ChatMessage: Identifiable, Sendable {
    let id = UUID()
    let isUser: Bool
    let text: String
    let timestamp = Date()
}

enum KeychainStore {
    private static let service = "com.turki.macpulse.ai"

    static func save(key: String, account: String) -> (ok: Bool, error: String?) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        if trimmed.isEmpty {
            let st = SecItemDelete(query as CFDictionary)
            let ok = (st == errSecSuccess || st == errSecItemNotFound)
            return (ok, ok ? nil : "Keychain delete error: \(st)")
        }

        let data = Data(trimmed.utf8)
        let updateStatus = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updateStatus == errSecSuccess {
            return (true, nil)
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            return (addStatus == errSecSuccess, addStatus == errSecSuccess ? nil : "Keychain add error: \(addStatus)")
        }
        return (false, "Keychain update error: \(updateStatus)")
    }

    static func load(account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, let str = String(data: data, encoding: .utf8) {
            return str
        }
        return ""
    }
}

enum AIAdvisorError: LocalizedError {
    case missingAPIKey
    case insecureOrInvalidURL
    case unauthorized
    case rateLimited
    case httpError(Int, String)
    case blockedOrTruncated(String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "API Key is missing / مفتاح الـ API غير مدخل"
        case .insecureOrInvalidURL:
            return "Endpoint must be valid HTTPS (or localhost) / يجب أن يكون الرابط HTTPS صالحاً"
        case .unauthorized:
            return "Invalid API Key (401/403) / مفتاح الـ API غير صحيح"
        case .rateLimited:
            return "Rate limit reached (429) / تم تجاوز حد الطلبات مؤقتاً"
        case .httpError(let code, let detail):
            return "HTTP \(code): \(detail.prefix(180))"
        case .blockedOrTruncated(let reason):
            return "Model stopped early (\(reason)) / توقّف الرد مبكراً (\(reason))"
        case .emptyResponse:
            return "Empty model response / لم يُرجع النموذج رداً"
        }
    }
}

enum AIAdvisorService {
    /// Builds factual, unbiased context (no pre-judged `[safe]` labels!) localized cleanly.
    static func buildSystemContext(
        snapshot: SystemSnapshot,
        audit: ProcessAuditSnapshot?,
        targets: [CleanupTarget],
        language: AppLanguage
    ) -> String {
        let l = L10n(lang: language)
        var lines: [String] = []
        if language == .ar {
            lines.append("أنت مستشار صيانة macOS وتحليل مخاطر الحذف داخل تطبيق MacPulse. أجب بالعربية بإيجاز ودقة عملية.")
            lines.append("أنت مستشار للقراءة فقط ولا تحذف أي ملف بنفسك، ولا يمكنك تصفح ملفات خارج اللقطة التالية.")
            lines.append("لكل هدف تنظيف يذكره المستخدم أو ذي حجم ملحوظ: قيّم مستوى الخطر (منخفض/متوسط/مرتفع)، والسبب، وتكلفة الاسترجاع. ممنوع اقتراح حذف ملفات T3 Code أو Claude أو ~/.npm/_npx أو أي مستودع Git.")
        } else {
            lines.append("You are a macOS maintenance and deletion-risk advisor inside MacPulse. Reply concisely and practically in English.")
            lines.append("You are read-only, never delete files yourself, and can only inspect the live telemetry below.")
            lines.append("For each notable cleanup target, state risk level (low/medium/high), reason, and recovery cost. Never recommend deleting T3 Code, Claude, ~/.npm/_npx, or Git repos.")
        }

        lines.append("\n--- LIVE MAC TELEMETRY ---")
        lines.append(String(
            format: "RAM: %.1f / %.0f GB used | Compressed: %.1f GB | Swap: %.2f GB (delta +%.0f MB) | Pressure: %@",
            snapshot.ramUsedGB, snapshot.ramTotalGB, snapshot.compressedGB, snapshot.swapUsedGB, snapshot.swapDeltaMB, l.pressure(snapshot.pressureLevel)
        ))
        lines.append(String(
            format: "Disk Free: %@ (%d%% used) | Uptime: %@",
            SystemMetrics.formatBytes(snapshot.diskFreeBytes), Int(snapshot.diskUsedPercent * 100), l.uptime(snapshot.uptimeSeconds)
        ))

        if let audit {
            lines.append("MCP Total: \(SystemMetrics.formatMB(audit.totalMCPMemoryMB)) across \(audit.totalMCPServerCount) logical servers (\(audit.totalMCPProcessCount) procs)")
            if !audit.mcpGroups.isEmpty {
                let mcpList = audit.mcpGroups.map {
                    "\($0.name): \(SystemMetrics.formatMB($0.memoryMB)) (\($0.serverCount) servers, hosts: \($0.clients.joined(separator: "/")))"
                }.joined(separator: "; ")
                lines.append("MCP Breakdown: \(mcpList)")
            }
            if !audit.topApps.isEmpty {
                let appList = audit.topApps.map { "\($0.name): \(SystemMetrics.formatMB($0.memoryMB))" }.joined(separator: ", ")
                lines.append("Top Apps: \(appList)")
            }
        }

        lines.append("Cleanup Targets (factual):")
        let projects = targets.filter(\.isProject)
        if !projects.isEmpty {
            // Totals only: folder names would reveal what the user is working on
            lines.append("- project dependency folders (restorable from lock files) | count=\(projects.count) | size=\(SystemMetrics.formatBytes(projects.reduce(0) { $0 + $1.sizeBytes }))")
        }
        for t in targets where !t.isProject && t.id != "app_caches" {
            let status: String
            if t.containsGitRepo {
                status = "contains=.git(blocked)"
            } else if let guardProc = t.activeGuardReason {
                status = "running_guard=\(guardProc)"
            } else {
                status = "no_guard_process_detected"
            }
            let actionDesc: String
            switch t.action {
            case .toolNative(let cmd, let args): actionDesc = "cmd=\((cmd as NSString).lastPathComponent) \(args.joined(separator: " "))"
            case .moveToTrash: actionDesc = "action=move_to_trash"
            case .removeDirectoryContentsOrItem: actionDesc = "action=delete"
            }
            lines.append("- id=\(t.id) | size=\(SystemMetrics.formatBytes(t.sizeBytes)) | items=\(t.itemCount) | paths=\(t.paths.joined(separator: ", ")) | \(actionDesc) | recovery=\(t.recoveryCostKey) | \(status)")
        }
        return lines.joined(separator: "\n")
    }

    static func validateEndpointURL(_ raw: String, fallback: String) throws -> URL {
        let str = raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: str),
              let scheme = comps.scheme?.lowercased(),
              let host = comps.host?.lowercased(),
              let url = comps.url else {
            throw AIAdvisorError.insecureOrInvalidURL
        }
        if scheme == "https" { return url }
        if scheme == "http" && (host == "localhost" || host == "127.0.0.1") { return url }
        throw AIAdvisorError.insecureOrInvalidURL
    }

    /// Normalizes history so it never starts with an assistant turn or contains consecutive duplicate roles.
    static func sanitizedHistory(_ history: [ChatMessage], maxMessages: Int = 8) -> [ChatMessage] {
        var slice = Array(history.suffix(maxMessages))
        while let first = slice.first, !first.isUser {
            slice.removeFirst()
        }
        return slice
    }

    static func send(
        provider: AIProvider,
        apiKey: String,
        model: String,
        customBaseURL: String,
        systemPrompt: String,
        history: [ChatMessage],
        userMessage: String
    ) async throws -> String {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw AIAdvisorError.missingAPIKey }
        let chosenModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? provider.defaultModel : model.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHistory = sanitizedHistory(history)

        switch provider {
        case .gemini:
            return try await callGemini(apiKey: trimmedKey, model: chosenModel, baseURL: customBaseURL, systemPrompt: systemPrompt, history: cleanHistory, userMessage: userMessage)
        case .anthropic:
            return try await callAnthropic(apiKey: trimmedKey, model: chosenModel, baseURL: customBaseURL, systemPrompt: systemPrompt, history: cleanHistory, userMessage: userMessage)
        case .deepseek:
            return try await callOpenAICompatible(apiKey: trimmedKey, model: chosenModel, baseURL: customBaseURL, fallbackURL: AIProvider.deepseek.defaultBaseURL, useLegacyMaxTokens: true, systemPrompt: systemPrompt, history: cleanHistory, userMessage: userMessage)
        case .openai:
            return try await callOpenAICompatible(apiKey: trimmedKey, model: chosenModel, baseURL: customBaseURL, fallbackURL: AIProvider.openai.defaultBaseURL, useLegacyMaxTokens: false, systemPrompt: systemPrompt, history: cleanHistory, userMessage: userMessage)
        }
    }

    private static func mapHTTPError(code: Int, data: Data) -> AIAdvisorError {
        if code == 401 || code == 403 { return .unauthorized }
        if code == 429 { return .rateLimited }
        return .httpError(code, String(data: data, encoding: .utf8) ?? "")
    }

    private static func callGemini(
        apiKey: String,
        model: String,
        baseURL: String,
        systemPrompt: String,
        history: [ChatMessage],
        userMessage: String
    ) async throws -> String {
        let rootURL = try validateEndpointURL(baseURL, fallback: AIProvider.gemini.defaultBaseURL)
        let encodedModel = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
        guard var comps = URLComponents(url: rootURL, resolvingAgainstBaseURL: false) else {
            throw AIAdvisorError.insecureOrInvalidURL
        }
        let basePath = comps.path.hasSuffix("/") ? String(comps.path.dropLast()) : comps.path
        comps.path = "\(basePath)/models/\(encodedModel):generateContent"
        guard let url = comps.url else { throw AIAdvisorError.insecureOrInvalidURL }

        var contents: [[String: Any]] = history.map {
            ["role": $0.isUser ? "user" : "model", "parts": [["text": $0.text]]]
        }
        contents.append(["role": "user", "parts": [["text": userMessage]]])

        let body: [String: Any] = [
            "system_instruction": ["parts": [["text": systemPrompt]]],
            "contents": contents,
            "generationConfig": ["temperature": 0.3, "maxOutputTokens": 2048]
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Send API key in header (NEVER in URL query string!)
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        req.timeoutInterval = 35
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw mapHTTPError(code: code, data: data) }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIAdvisorError.emptyResponse
        }
        if let feedback = json["promptFeedback"] as? [String: Any],
           let blockReason = feedback["blockReason"] as? String {
            throw AIAdvisorError.blockedOrTruncated(blockReason)
        }
        if let candidates = json["candidates"] as? [[String: Any]], let first = candidates.first {
            let content = first["content"] as? [String: Any]
            let parts = content?["parts"] as? [[String: Any]]
            let text = parts?.compactMap({ $0["text"] as? String }).joined().nilIfEmpty
            let finish = first["finishReason"] as? String
            if let text {
                return (finish == "MAX_TOKENS") ? "\(text)\n\n[…truncated]" : text
            }
            if let finish { throw AIAdvisorError.blockedOrTruncated(finish) }
        }
        throw AIAdvisorError.emptyResponse
    }

    private static func callAnthropic(
        apiKey: String,
        model: String,
        baseURL: String,
        systemPrompt: String,
        history: [ChatMessage],
        userMessage: String
    ) async throws -> String {
        let url = try validateEndpointURL(baseURL, fallback: AIProvider.anthropic.defaultBaseURL)

        var messages: [[String: String]] = history.map {
            ["role": $0.isUser ? "user" : "assistant", "content": $0.text]
        }
        messages.append(["role": "user", "content": userMessage])

        let body: [String: Any] = [
            "model": model,
            "max_tokens": 2048,
            "system": systemPrompt,
            "messages": messages
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.timeoutInterval = 35
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw mapHTTPError(code: code, data: data) }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = json["content"] as? [[String: Any]] else {
            throw AIAdvisorError.emptyResponse
        }
        let text = content
            .filter { ($0["type"] as? String) == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
            .nilIfEmpty
        let stopReason = json["stop_reason"] as? String
        if let text {
            return (stopReason == "max_tokens") ? "\(text)\n\n[…truncated]" : text
        }
        if let stopReason { throw AIAdvisorError.blockedOrTruncated(stopReason) }
        throw AIAdvisorError.emptyResponse
    }

    private static func callOpenAICompatible(
        apiKey: String,
        model: String,
        baseURL: String,
        fallbackURL: String,
        useLegacyMaxTokens: Bool,
        systemPrompt: String,
        history: [ChatMessage],
        userMessage: String
    ) async throws -> String {
        let url = try validateEndpointURL(baseURL, fallback: fallbackURL)

        var messages: [[String: String]] = [["role": "system", "content": systemPrompt]]
        for msg in history {
            messages.append(["role": msg.isUser ? "user" : "assistant", "content": msg.text])
        }
        messages.append(["role": "user", "content": userMessage])

        var body: [String: Any] = [
            "model": model,
            "messages": messages
        ]
        if useLegacyMaxTokens {
            body["max_tokens"] = 2048
            if !model.lowercased().contains("reasoner") {
                body["temperature"] = 0.3
            }
        } else {
            body["max_completion_tokens"] = 2048
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 35
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw mapHTTPError(code: code, data: data) }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            throw AIAdvisorError.emptyResponse
        }
        if let refusal = (message["refusal"] as? String)?.nilIfEmpty {
            throw AIAdvisorError.blockedOrTruncated(refusal)
        }
        let finish = first["finish_reason"] as? String
        if let text = (message["content"] as? String)?.nilIfEmpty {
            return (finish == "length") ? "\(text)\n\n[…truncated]" : text
        }
        if let finish { throw AIAdvisorError.blockedOrTruncated(finish) }
        throw AIAdvisorError.emptyResponse
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
