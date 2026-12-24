# MacPulse

<p align="center">
  <strong>تطبيق macOS خفيف جداً ومفتوح المصدر لمراقبة الرام والقرص وسيرفرات MCP والتنظيف الآمن المجدول</strong><br/>
  <em>Ultra-lightweight (~17 MB RAM) native SwiftUI menu bar monitor, MCP watchdog, safe dev/AI cache cleaner, and optional read-only AI risk advisor for Apple Silicon Macs.</em>
</p>

---

## المميزات (العربية)

صُمّم **MacPulse** خصيصاً لأجهزة ماك (وخصوصاً 8 GB RAM) ولمطوري أدوات الذكاء الاصطناعي (Claude Desktop، Claude CLI، T3 Code، Codex، Xcode):

- **خفيف جداً (~1.2 MB حجم التطبيق، ~17 MB رام):** مبني بـ Swift 6 / SwiftUI الأصلي بدون Electron أو أي مكتبات خارجية، ويستخدم واجهات Mach و `proc_pid_rusage` مباشرة.
- **مراقب حي من شريط القائمة:** المساحة الحرة الفعلية، استهلاك الرام والذاكرة المضغوطة، الـ Swap، وضغط الذاكرة.
- **مراقب سيرفرات MCP:** يجمّع السيرفرات حسب السيرفر المنطقي والعميل الأب (Claude Desktop / Claude CLI / T3 Code / Codex / Antigravity) ليكشف النسخ المكررة التي تستنزف الرام.
- **تنظيف آمن مخصّص للمطورين والـ AI:**
  - ينظّف كاشات مثل `Chrome code_sign_clone`، `uv` (عبر `uv cache prune` الرسمي)، `HyperFrames`، `Blender/Clang`، `~/.codex/cache`، `Homebrew/pip/npm _cacache`.
  - **حماية صارمة (Fail-Closed):** قائمة مسارات محددة بدقة، رفض الروابط الرمزية (`lstat`)، حظر أي مجلد يحتوي `.git`، فحص العمليات النشطة قبل حذف كل هدف، **ولا يمس أبداً** T3 Code أو Claude أو `~/.npm/_npx`.
  - نقل اختياري لـ `antigravity/scratch` إلى سلة المهملات فقط، و `Xcode DerivedData` اختياري بالكامل.
- **جدولة دورية بالخلفية (`launchd`):** أسبوعياً / كل 3 أيام / يومياً + إشعار macOS عند تحرير مساحة + تشغيل عند بدء الجهاز عبر `SMAppService`.
- **مستشار ذكاء اصطناعي اختياري (قراءة فقط):** يدعم **Google Gemini** و **Anthropic Claude** و **DeepSeek** و **OpenAI / OpenRouter** لتحليل مخاطر الحذف والمحادثة حول وضع جهازك — المفتاح يُحفظ مشفّراً في **macOS Keychain** ولا يحذف النموذج أي ملف بنفسه أبداً.
- **ثنائي اللغة بالكامل:** تبديل فوري بين العربية (RTL) والإنجليزية (LTR).

---

## Features (English)

- **Native & Ultra-Light (~1.2 MB binary, ~17 MB RAM):** Pure Swift 6 + SwiftUI (`MenuBarExtra`) with Mach VM, `sysctl`, and `proc_pid_rusage` (no Electron, no third-party dependencies).
- **MCP Watchdog:** Groups active MCP servers by logical server and owning host app (`Claude Desktop`, `Claude CLI`, `T3 Code`, `Codex`, `Antigravity`) plus top memory apps including iOS Simulator.
- **Safe Dev & AI Cache Cleaner:** Strict per-target path allowlist, `lstat` symlink rejection, `.git` repo protection, fail-closed live process guards (matching both executable and arguments), advisory `flock` locking, and official `uv cache prune`. Never touches T3 Code, Claude, or `~/.npm/_npx`.
- **Background Scheduling:** Modern `launchctl bootstrap/bootout` verification + `SMAppService.mainApp` login item + structured JSONL history log.
- **Optional Read-Only Cloud AI Risk Advisor:** Supports **Gemini**, **Claude**, **DeepSeek**, and **OpenAI-compatible** endpoints with macOS Keychain key storage.
- **Bilingual UI:** Instant Arabic (RTL) / English (LTR) toggle.

---

## التثبيت والتشغيل | Installation

### Option 1: Download Prebuilt App (Apple Silicon / macOS 13+)
1. Download `MacPulse-v2.1.0-arm64.zip` from [Releases](https://github.com/TurkiHassan/MacPulse/releases).
2. Unzip and drag `MacPulse.app` into `/Applications`.
3. Because the prebuilt zip is ad-hoc signed (no Apple Developer notarization), remove the quarantine flag once:
   ```zsh
   xattr -cr /Applications/MacPulse.app
   open /Applications/MacPulse.app
   ```

### Option 2: Build from Source (Recommended — ~15 seconds)
Requires macOS 13+ on Apple Silicon and Xcode Command Line Tools (`xcode-select --install`):
```zsh
git clone https://github.com/TurkiHassan/MacPulse.git
cd MacPulse
./build.sh
open /Applications/MacPulse.app
```

---

## أوامر الطرفية | CLI Usage

`build.sh` installs a quick symlink at `~/.local/bin/macpulse`:
```zsh
macpulse --status       # Disk, RAM, Swap, and MCP server breakdown
macpulse --dry-run      # Preview what auto-clean would free (no deletions)
macpulse --auto-clean   # Run safe periodic cleanup immediately
```

---

## License

MIT © 2026 Turki Hassan
