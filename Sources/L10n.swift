import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case ar = "ar"
    case en = "en"

    var id: String { rawValue }

    var toggleLabel: String {
        switch self {
        case .ar: return "EN"
        case .en: return "عربي"
        }
    }

    var layoutDirection: LayoutDirection {
        self == .ar ? .rightToLeft : .leftToRight
    }
}

struct L10n: Sendable {
    let lang: AppLanguage

    func t(_ ar: String, _ en: String) -> String {
        guard lang == .ar else { return en }
        // An Arabic sentence that opens with a Latin name would otherwise be laid out left to right
        guard let first = ar.unicodeScalars.first, first.isASCII, first != " " else { return ar }
        return "\u{200F}" + ar
    }

    /// Keeps "5.5 GB" in reading order inside a right-to-left sentence.
    private func ltr(_ text: String) -> String {
        lang == .ar ? "\u{2066}\(text)\u{2069}" : text
    }

    func bytes(_ value: UInt64) -> String { ltr(SystemMetrics.formatBytes(value).replacingOccurrences(of: ".0 GB", with: " GB")) }
    func mb(_ value: Double) -> String { ltr(SystemMetrics.formatMB(value)) }

    /// Arabic counts: one, two, 3–10 and 11+ each take a different noun form.
    private func count(_ n: Int, one: String, two: String, few: String, many: String, en: String) -> String {
        guard lang == .ar else { return "\(n) \(en)\(n == 1 ? "" : "s")" }
        switch n {
        case 1: return one
        case 2: return two
        case _ where (3...10).contains(n % 100): return "\(n) \(few)"
        default: return "\(n) \(many)"
        }
    }

    func servers(_ n: Int) -> String {
        count(n, one: "سيرفر واحد", two: "سيرفران", few: "سيرفرات", many: "سيرفرًا", en: "server")
    }

    func servers(_ n: Int, of kind: String) -> String {
        lang == .en
            ? "\(n) \(kind) server\(n == 1 ? "" : "s")"
            : "\u{200F}" + count(n, one: "سيرفر \(kind) واحد", two: "سيرفرا \(kind)", few: "سيرفرات \(kind)", many: "سيرفر \(kind)", en: "")
    }

    func processes(_ n: Int) -> String {
        lang == .en && n != 1
            ? "\(n) processes"
            : count(n, one: "عملية واحدة", two: "عمليتان", few: "عمليات", many: "عملية", en: "process")
    }

    /// Follows a verbal noun, as in «تنظيف عنصرين».
    func items(_ n: Int) -> String {
        count(n, one: "عنصر واحد", two: "عنصرين", few: "عناصر", many: "عنصرًا", en: "item")
    }

    func category(_ category: DiskCategory) -> String {
        switch category {
        case .projects: return t("مجلدات العمل", "Work folders")
        case .apps: return t("التطبيقات وبياناتها", "Apps and their data")
        case .xcode: return t("Xcode والمحاكيات", "Xcode and simulators")
        case .caches: return t("الأدوات والكاشات", "Tools and caches")
        case .aiTools: return t("أدوات الذكاء الاصطناعي", "AI tools")
        }
    }

    func diskItemTitle(_ item: DiskItem) -> String {
        if item.path == DiskMapScanner.runtimesPath { return t("أنظمة المحاكيات (iOS وغيره)", "Simulator runtimes") }
        if item.path == "/Library/Developer/CoreSimulator" { return t("ملفات تشغيل المحاكيات", "Simulator support files") }
        if item.path.hasSuffix("/Library/Developer/CoreSimulator") { return t("بيانات المحاكيات", "Simulator data") }
        if item.path.hasSuffix("/Library/Caches") { return t("كاشات التطبيقات", "App caches") }
        return ltr(item.title)
    }

    func pressure(_ level: MemoryPressureLevel) -> String {
        switch level {
        case .normal: return t("لا ضغط", "No pressure")
        case .warning: return t("ضغط متوسط", "Some pressure")
        case .critical: return t("ضغط شديد", "High pressure")
        }
    }

    func uptime(_ seconds: TimeInterval) -> String {
        let totalHours = Int(seconds) / 3600
        let days = totalHours / 24
        let hours = totalHours % 24
        if days > 0 {
            return lang == .ar ? "\(days) يوم و \(hours) ساعة" : "\(days)d \(hours)h"
        }
        if hours > 0 {
            return lang == .ar ? "\(hours) ساعة" : "\(hours)h"
        }
        let mins = max(1, Int(seconds) / 60)
        return lang == .ar ? "\(mins) دقيقة" : "\(mins)m"
    }

    func frequency(_ freq: AutoCleanFrequency) -> String {
        switch freq {
        case .weekly: return t("أسبوعيًا (كل جمعة 3:00 ص)", "Weekly (Fri 3:00 AM)")
        case .every3Days: return t("كل 3 أيام (3:00 ص)", "Every 3 days (3:00 AM)")
        case .daily: return t("يوميًا (3:00 ص)", "Daily (3:00 AM)")
        }
    }

    /// Where a project's folder lives. Its subtitle names the folder that would be deleted.
    func projectPath(_ target: CleanupTarget) -> String? {
        target.isProject ? target.title.map { ltr(($0 as NSString).deletingLastPathComponent) } : nil
    }

    func targetTitle(_ target: CleanupTarget) -> String {
        if let title = target.title { return ltr(title) }
        switch target.id {
        case "playwright_browsers": return t("متصفحات Playwright", "Playwright browsers")
        case "app_caches": return t("كاشات التطبيقات المغلقة", "Caches of closed apps")
        case "chrome_clones": return t("نسخ Chrome المؤقتة", "Chrome temporary copies")
        case "uv_cache": return t("كاش uv لحزم Python", "Python uv cache")
        case "hyperframes_cache": return t("كاش HyperFrames", "HyperFrames cache")
        case "blender_clang": return t("كاش Blender وClang", "Blender and Clang caches")
        case "codex_cache": return t("كاش Codex", "Codex cache")
        case "pkg_caches": return t("كاشات Homebrew وpip وnpm", "Homebrew, pip and npm caches")
        case "browser_caches": return t("كاش المتصفحات", "Browser caches")
        case "antigravity_scratch": return t("مجلد Antigravity المؤقت", "Antigravity scratch folder")
        case "xcode_derived": return "Xcode DerivedData"
        default: return target.id
        }
    }

    func targetSubtitle(_ target: CleanupTarget) -> String {
        if target.isProject, let command = target.restoreCommand {
            let folder = ((target.paths.first ?? "") as NSString).lastPathComponent
            return t("\(ltr(folder)) · تعود بالأمر \(ltr(command))", "\(folder) · comes back with \(command)")
        }
        switch target.id {
        case "playwright_browsers": return t("تعود بالأمر \(ltr("npx playwright install"))", "Come back with npx playwright install")
        case "app_caches": return t("ملفات مؤقتة تنشئها التطبيقات من جديد، عدا Apple وClaude وT3 Code", "Temporary files that apps recreate, except Apple, Claude and T3 Code")
        case "chrome_clones": return t("نسخ مؤقتة يتركها Chrome بعد التحديث", "Temporary copies Chrome leaves after updating")
        case "uv_cache": return t("يحذف uv ما لم يعد مستخدمًا فقط", "uv removes only what is no longer used")
        case "hyperframes_cache": return t("إطارات وفيديوهات مؤقتة", "Temporary frames and video")
        case "blender_clang": return t("ملفات ترجمة مؤقتة", "Temporary compiler files")
        case "codex_cache": return t("تبقى الجلسات والمهارات كما هي", "Sessions and skills stay")
        case "pkg_caches": return t("حزم منزّلة تُنزَّل من جديد عند الحاجة", "Downloaded packages, fetched again when needed")
        case "browser_caches": return t("كاش Ardia وChrome", "Ardia and Chrome cache")
        case "antigravity_scratch": return t("يُنقل إلى سلة المهملات", "Moved to the Trash")
        case "xcode_derived": return t("نواتج بناء Xcode. البناء التالي سيستغرق وقتًا أطول", "Xcode build output. The next build takes longer")
        default: return ""
        }
    }

    func guardLabel(_ reason: String) -> String {
        if reason == "ps_unavailable" {
            return t("تعذر فحص العمليات", "Process check failed")
        }
        return t("\(reason) شغال", "\(reason) running")
    }
}
