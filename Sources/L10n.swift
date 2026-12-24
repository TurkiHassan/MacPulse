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
        lang == .ar ? ar : en
    }

    func pressure(_ level: MemoryPressureLevel) -> String {
        switch level {
        case .normal: return t("مستقر", "Normal")
        case .warning: return t("ضغط متوسط", "Warning")
        case .critical: return t("ضغط مرتفع", "Critical")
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
        case .weekly: return t("أسبوعياً (كل جمعة 3:00 ص)", "Weekly (Fri 3:00 AM)")
        case .every3Days: return t("كل 3 أيام (فحص يومي + 72 ساعة)", "Every 3 Days (72h gate)")
        case .daily: return t("يومياً (3:00 ص)", "Daily (3:00 AM)")
        }
    }

    func targetTitle(_ target: CleanupTarget) -> String {
        switch target.id {
        case "chrome_clones": return t("نسخ توقيع Chrome المؤقتة", "Chrome Code-Sign Clones")
        case "uv_cache": return t("كاش حزم Python (uv)", "Python uv Cache (prune)")
        case "hyperframes_cache": return t("كاش HyperFrames المؤقت", "HyperFrames Temp Cache")
        case "blender_clang": return t("كاش Blender و Clang", "Blender & Clang Caches")
        case "codex_cache": return t("كاش Codex", "Codex Cache")
        case "pkg_caches": return t("كاشات Homebrew / pip / npm", "Homebrew / pip / npm Caches")
        case "browser_caches": return t("كاش المتصفحات (عند إغلاقها)", "Browser Caches (Closed)")
        case "antigravity_scratch": return t("مجلد Antigravity المؤقت (→ السلة)", "Antigravity Scratch (→ Trash)")
        case "xcode_derived": return "Xcode DerivedData"
        default: return target.id
        }
    }

    func targetSubtitle(_ target: CleanupTarget) -> String {
        switch target.id {
        case "chrome_clones": return t("حزم تحديثات Chrome المكررة في /var/folders", "Stale Chrome .app clones in /var/folders")
        case "uv_cache": return t("يستخدم uv cache prune الرسمي بأمان", "Uses official `uv cache prune` safely")
        case "hyperframes_cache": return t("ملفات استخراج وفيديو مؤقتة", "Temporary extracted frames & video cache")
        case "blender_clang": return t("كاش المظلّلات والترجمة المؤقت", "Temporary shader & compiler caches")
        case "codex_cache": return t("~/.codex/cache فقط (يحفظ الجلسات والمهارات)", "~/.codex/cache only (keeps sessions & skills)")
        case "pkg_caches": return t("يستثني ~/.npm/_npx لحماية سيرفرات MCP", "Skips ~/.npm/_npx to protect MCP servers")
        case "browser_caches": return t("كاش Ardia و Chrome فقط إذا كان المتصفح مغلقاً", "Ardia & Chrome cache only while closed")
        case "antigravity_scratch": return t("اختياري — ينقل للسلة ويرفض أي مجلد Git", "Opt-in — moves to Trash, blocks Git repos")
        case "xcode_derived": return t("اختياري — يُترك دون حذف تلقائي لحماية مشاريع iOS", "Opt-in — excluded from auto-clean for iOS")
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
