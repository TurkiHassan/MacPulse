# MacPulse

<p align="center">
  <strong>تطبيق macOS خفيف ومفتوح المصدر يعرض ما يستهلك الذاكرة والقرص، ويوقف سيرفرات MCP، وينظّف بأمان</strong><br/>
  <em>Lightweight (~16 MB RAM idle, ~50 MB in use) native SwiftUI menu bar monitor, MCP watchdog, disk map, safe dev/AI cache cleaner, and optional read-only AI risk advisor for Apple Silicon Macs.</em>
</p>

---

## المميزات (العربية)

صُمّم **MacPulse** خصيصاً لأجهزة ماك (وخصوصاً 8 GB RAM) ولمطوري أدوات الذكاء الاصطناعي (Claude Desktop، Claude CLI، T3 Code، Codex، Xcode):

- **خفيف (~2 MB حجم التطبيق، ~16 MB رام في الخمول ونحو 50 MB بعد فتح النافذة):** مبني بـ Swift 6 / SwiftUI الأصلي بدون Electron أو أي مكتبات خارجية، ويستخدم واجهات Mach و `proc_pid_rusage` مباشرة.
- **مراقب حي من شريط القائمة:** خلاصة بجملة واحدة، واتجاه الذاكرة في آخر 20 دقيقة، والذاكرة المضغوطة والـ Swap، وأكبر المستهلكين.
- **مراقب سيرفرات MCP:** يجمّع السيرفرات حسب السيرفر المنطقي والعميل الأب (Claude Desktop / Claude CLI / T3 Code / Codex / Antigravity) ليكشف النسخ المكررة التي تستنزف الرام.
- **إيقاف وإغلاق بعد التأكيد:** يوقف سيرفر MCP بـ `SIGTERM` بعد التحقق من هوية العملية (PID ووقت بدئها)، ويغلق التطبيقات إغلاقًا عاديًا يتيح حفظ العمل. لا يغلق أساسيات macOS ولا يفرض الإيقاف.
- **خريطة القرص (عرض فقط):** أكبر المجلدات في المشاريع والتطبيقات وXcode والكاشات وأدوات AI. لا يفحص Desktop أو Documents أو Downloads أو الصور والفيديو.
- **المحاكيات:** يعرض حجم كل محاكي iOS، ويمسح بيانات المحاكي المغلق بعد التأكيد.
- **تنظيف آمن مخصّص للمطورين والـ AI:**
  - ينظّف كاشات مثل `Chrome code_sign_clone`، `uv` (عبر `uv cache prune` الرسمي)، `HyperFrames`، `Blender/Clang`، `~/.codex/cache`، `Homebrew/pip/npm _cacache`.
  - **حماية صارمة (Fail-Closed):** قائمة مسارات محددة بدقة، رفض الروابط الرمزية (`lstat`)، حظر أي مجلد يحتوي `.git`، فحص العمليات النشطة قبل حذف كل هدف، **ولا يمس أبداً** T3 Code أو Claude أو `~/.npm/_npx`.
  - **تبعيات المشاريع (اختياري):** `node_modules` و `Pods` و `.build` و `target`، بشرط وجود lock file بجوارها وألا تكون مستخدمة الآن. يعرض أمر الاستعادة قبل الحذف ويحفظه بعده.
  - **لا يحذف نماذج الذكاء الاصطناعي أبدًا**، بل يعرض حجمها ومكانها فقط. ولا يلمس `out` و `dist` ولا بيئات Python.
  - نقل اختياري لـ `antigravity/scratch` إلى سلة المهملات فقط، و `Xcode DerivedData` اختياري بالكامل.
- **جدولة دورية بالخلفية (`launchd`):** أسبوعياً / كل 3 أيام / يومياً + إشعار macOS عند تحرير مساحة + تشغيل عند بدء الجهاز عبر `SMAppService`.
- **مستشار ذكاء اصطناعي اختياري (قراءة فقط):** يدعم **Google Gemini** و **Anthropic Claude** و **DeepSeek** و **OpenAI / OpenRouter** لتحليل مخاطر الحذف والمحادثة حول وضع جهازك — المفتاح يُحفظ مشفّراً في **macOS Keychain** ولا يحذف النموذج أي ملف بنفسه أبداً.
- **ثنائي اللغة بالكامل:** تبديل فوري بين العربية (RTL) والإنجليزية (LTR).

---

## Features (English)

- **Native & Light (~2 MB app, ~16 MB RAM idle, ~50 MB in use):** Pure Swift 6 + SwiftUI (`MenuBarExtra`) with Mach VM, `sysctl`, and `proc_pid_rusage` (no Electron, no third-party dependencies).
- **MCP Watchdog:** Groups active MCP servers by logical server and owning host app (`Claude Desktop`, `Claude CLI`, `T3 Code`, `Codex`, `Antigravity`) plus top memory apps including iOS Simulator.
- **Stop and quit, with confirmation:** Stops an MCP server with `SIGTERM` after checking each process by PID and start time. Quits apps the normal way, so they can still ask to save. Never force-kills, and never quits macOS essentials.
- **Disk map (view only):** The largest folders across projects, apps, Xcode, caches and AI tools. Desktop, Documents, Downloads and media folders are never scanned.
- **Simulators:** Shows the size of each iOS simulator and erases a shut-down one after confirmation.
- **Safe Dev & AI Cache Cleaner:** Strict per-target path allowlist, `lstat` symlink rejection, `.git` repo protection, fail-closed live process guards (matching both executable and arguments), advisory `flock` locking, and official `uv cache prune`. Never touches T3 Code, Claude, or `~/.npm/_npx`.
- **Project dependencies (opt-in):** `node_modules`, `Pods`, `.build` and `target`, only when a lock file sits next to them and nothing is using them. The restore command is shown before deletion and logged after it.
- **AI models are never deleted.** MacPulse only shows their size and location. Output folders such as `out` and `dist`, and Python environments, are never touched either.
- **Background Scheduling:** Modern `launchctl bootstrap/bootout` verification + `SMAppService.mainApp` login item + structured JSONL history log.
- **Optional Read-Only Cloud AI Risk Advisor:** Supports **Gemini**, **Claude**, **DeepSeek**, and **OpenAI-compatible** endpoints with macOS Keychain key storage.
- **Bilingual UI:** Instant Arabic (RTL) / English (LTR) toggle.

---

## التثبيت والتشغيل | Installation

### Option 1: Download Prebuilt App (Apple Silicon / macOS 13+)
1. Download `MacPulse-v2.2.0-arm64.zip` from [Releases](https://github.com/TurkiHassan/MacPulse/releases).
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
./build.sh                # builds and installs into /Applications
open /Applications/MacPulse.app
```
`./build.sh --no-install` builds into `build/` only. `./Tests/run.sh` runs the safety checks inside a throwaway home folder.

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
