import Foundation
import Darwin

// Dependency-free checks for the code that deletes files, signals processes or erases simulators.
// Run with ./Tests/run.sh

var failures = 0
@MainActor func check(_ condition: Bool, _ name: String) {
    print("\(condition ? "PASS" : "FAIL")  \(name)")
    if !condition { failures += 1 }
}

let fm = FileManager.default
let root = NSTemporaryDirectory() + "macpulse-tests-\(UUID().uuidString)"
try! fm.createDirectory(atPath: root, withIntermediateDirectories: true)
@MainActor func dir(_ p: String) -> String {
    let full = "\(root)/\(p)"
    try! fm.createDirectory(atPath: full, withIntermediateDirectories: true)
    return full
}
@MainActor func write(_ p: String, _ s: String) { try! s.write(toFile: "\(root)/\(p)", atomically: true, encoding: .utf8) }

guard let fakeHomePath = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], CleanerEngine.homeDir == fakeHomePath else {
    print("Run ./Tests/run.sh: these checks delete files and need a throwaway home folder.")
    exit(2)
}

// MARK: Git protection
_ = dir("uv/sdists-v9"); write("uv/sdists-v9/.git", ""); write("uv/sdists-v9/data", "x")
check(!CleanerEngine.directoryStats(atPath: "\(root)/uv").containsGit, "uv's empty .git marker is not a repository")

_ = dir("repo/project/.git"); write("repo/project/.git/HEAD", "ref: refs/heads/main")
check(CleanerEngine.directoryStats(atPath: "\(root)/repo").containsGit, "a .git directory still blocks cleanup")

_ = dir("worktree/wt"); write("worktree/wt/.git", "gitdir: /somewhere/.git/worktrees/wt\n")
check(CleanerEngine.directoryStats(atPath: "\(root)/worktree").containsGit, "a worktree .git file still blocks cleanup")

_ = dir("locked/wt"); write("locked/wt/.git", "gitdir: /x"); chmod("\(root)/locked/wt/.git", 0)
check(CleanerEngine.directoryStats(atPath: "\(root)/locked").containsGit, "an unreadable .git file blocks cleanup (fail-closed)")

_ = dir("linked/wt"); symlink("/somewhere/.git", "\(root)/linked/wt/.git")
check(CleanerEngine.directoryStats(atPath: "\(root)/linked").containsGit, "a symlinked .git blocks cleanup")

let derived = "\(CleanerEngine.homeDir)/Library/Developer/Xcode/DerivedData/App-x"
check(!CleanerEngine.isRepositoryMarker("\(derived)/SourcePackages/checkouts/Pow/.git"), "Xcode's own package checkouts do not block DerivedData")
check(CleanerEngine.isRepositoryMarker("\(derived)/Build/mine/.git"), "any other repository in DerivedData still does")

// MARK: Stopping processes
func spawn(_ path: String, _ args: [String]) -> Process {
    let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try! p.run(); usleep(300_000); return p
}

let sleeper = spawn("/bin/sleep", ["60"])
let sleeperID = ProcessIdentity.current(sleeper.processIdentifier)
check(sleeperID != nil, "reads the identity of a live process")

let recycled = ProcessIdentity(pid: sleeper.processIdentifier, startSec: sleeperID!.startSec - 100, startUsec: 0, uid: getuid())
let stale = ProcessControl.stop([recycled], timeout: 0.5) { _ in true }
check(stale.signalled == 0 && sleeper.isRunning, "a recycled PID is never signalled")

let refused = ProcessControl.stop([sleeperID!], timeout: 0.5) { _ in false }
check(refused.signalled == 0 && sleeper.isRunning, "a process that no longer matches its group is never signalled")

let stopped = ProcessControl.stop([sleeperID!], timeout: 3) { _ in true }
check(stopped.signalled == 1 && stopped.survivors.isEmpty, "a verified process is stopped")

let stubborn = spawn("/bin/sh", ["-c", "trap '' TERM; while :; do sleep 0.2; done"])
let stubbornResult = ProcessControl.stop([ProcessIdentity.current(stubborn.processIdentifier)!], timeout: 1) { _ in true }
check(stubbornResult.survivors.count == 1 && stubborn.isRunning, "a process ignoring SIGTERM is reported, never force-killed")
kill(stubborn.processIdentifier, SIGKILL)

let foreign = ProcessIdentity.current(1).map { ProcessControl.stop([$0], timeout: 0.2) { _ in true }.signalled } ?? 0
check(foreign == 0, "launchd is never signalled")
let own = ProcessControl.stop([ProcessIdentity.current(getpid())!], timeout: 0.2) { _ in true }
check(own.signalled == 0, "MacPulse never signals itself")

check(ProcessControl.isProtectedBundle("com.apple.finder"), "Finder is protected")
check(ProcessControl.isProtectedBundle("com.turki.macpulse"), "MacPulse is protected")
check(!ProcessControl.isProtectedBundle("com.google.Chrome"), "Chrome can be quit")

// MARK: Simulators
let json = """
{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-5":[
 {"name":"Phone A","udid":"A745B493-F83E-4DAA-BBE1-1B0BFC57E2AA","state":"Shutdown","isAvailable":true,"dataPathSize":2800000000},
 {"name":"Phone B","udid":"A3BBE172-D9AE-4686-B1AF-D26F6B870047","state":"Booted","isAvailable":true,"dataPathSize":100},
 {"name":"Bad","udid":"all","state":"Shutdown","isAvailable":true,"dataPathSize":5}]}}
"""
let devices = SimulatorService.parseDevices(Data(json.utf8))
check(devices.count == 2, "a device without a real UDID is dropped, so `erase all` can never be sent")
check(devices.first?.name == "Phone A" && devices.first?.runtime == "iOS 26.5", "devices are sorted by size with a readable runtime")
check(devices.first?.canErase == true && devices.last?.canErase == false, "only a shut-down simulator can be erased")
check(SimulatorService.parseDevices(Data("oops".utf8)).isEmpty, "malformed simctl output yields no devices")

// MARK: Disk map
_ = dir("map/a"); _ = dir("map/b")
fm.createFile(atPath: "\(root)/map/a/big", contents: Data(count: 3_000_000))
link("\(root)/map/a/big", "\(root)/map/b/hardlink")
symlink("/", "\(root)/map/b/rootlink")
let size = DiskMapScanner.allocatedSize(of: "\(root)/map") ?? 0
check(size >= 3_000_000 && size < 3_200_000, "hard links count once and symlinks are not followed (\(size))")
check(DiskMapScanner.allocatedSize(of: "\(root)/missing") == nil, "a missing folder is absent, not zero")
let personal = ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", ".Trash"]
let fakeHome: (String) -> [String] = { $0 == "/Users/x" ? personal + ["Library", "dev", "Studio", ".cache", ".claude"] : ($0 == "/Users/x/dev" ? ["app"] : []) }
let scanned = DiskMapScanner.locations(home: "/Users/x", children: fakeHome).map(\.path)
check(!scanned.contains { path in personal.contains { path.hasPrefix("/Users/x/\($0)") } }, "personal folders are never scanned")
check(scanned.contains("/Users/x/dev/app") && scanned.contains("/Users/x/Studio") && scanned.contains("/Users/x/.cache"), "work folders and tool folders are")
check(!scanned.contains { a in scanned.contains { b in a != b && b.hasPrefix(a + "/") } }, "no measured folder contains another")
check(!ProjectArtifacts.defaultRoots.contains { root in personal.contains { root.hasSuffix("/\($0)") } }, "project cleanup never looks in personal folders")

// MARK: Project folders that a command can bring back
let projects = "\(root)/projects"
func artifact(_ p: String) -> CleanupTarget? { ProjectArtifacts.target(forPath: "\(projects)/\(p)", roots: [projects]) }
_ = dir("projects/web/node_modules/pkg"); write("projects/web/package-lock.json", "{}")
check(artifact("web/node_modules")?.restoreCommand == "npm ci", "node_modules with a lock file can go, and says how to restore it")
_ = dir("projects/pn/node_modules"); write("projects/pn/pnpm-lock.yaml", "")
check(artifact("pn/node_modules")?.restoreCommand?.hasPrefix("pnpm install") == true, "the restore command matches the package manager")
_ = dir("projects/nolock/node_modules"); write("projects/nolock/package.json", "{}")
check(artifact("nolock/node_modules") == nil, "node_modules without a lock file is refused")
_ = dir("projects/film/out"); write("projects/film/package-lock.json", "{}")
check(artifact("film/out") == nil, "rendered output is never a target")
_ = dir("projects/py/.venv"); write("projects/py/requirements.txt", "")
check(artifact("py/.venv") == nil, "Python environments are never a target")
_ = dir("projects/link"); write("projects/link/package-lock.json", "{}"); symlink("\(projects)/web/node_modules", "\(projects)/link/node_modules")
check(artifact("link/node_modules") == nil, "a symlinked node_modules is refused")
symlink("\(projects)/web", "\(projects)/alias")
check(artifact("alias/node_modules") == nil, "a project reached through a symlink is refused")
check(artifact("../projects/web/node_modules") == nil, "a path that is not already normalised is refused")
check(ProjectArtifacts.target(forPath: "\(projects)/web/node_modules", roots: ["\(root)/uv"]) == nil, "a folder outside the project roots is refused")

_ = dir("projects/vendored/node_modules"); write("projects/vendored/package-lock.json", "{}"); write("projects/vendored/node_modules/kept.js", "1")
for args in [["init", "-q"], ["add", "-A"]] {
    let git = spawn("/usr/bin/git", ["-C", "\(projects)/vendored"] + args); git.waitUntilExit()
}
check(artifact("vendored/node_modules") == nil, "node_modules committed to Git is refused")
let found = Set(ProjectArtifacts.find(roots: [projects]).map(\.paths[0]))
check(found == ["\(projects)/web/node_modules", "\(projects)/pn/node_modules"], "the search finds exactly the restorable folders")

let holder = Process(); holder.executableURL = URL(fileURLWithPath: "/bin/sleep"); holder.arguments = ["30"]
holder.currentDirectoryURL = URL(fileURLWithPath: "\(projects)/web/node_modules/pkg")
try! holder.run(); usleep(300_000)
let real = URL(fileURLWithPath: projects).resolvingSymlinksInPath().path
let realProjects = real.hasPrefix("/var/") ? "/private" + real : real
let openNow = OpenFiles.snapshot()
check(openNow?.holder(of: "\(realProjects)/web/node_modules") == "sleep", "a folder a process is working in counts as in use")
check(openNow?.holder(of: "\(realProjects)/pn/node_modules") == nil, "an idle folder does not")
check(openNow?.holder(of: "\(realProjects)/web/node_mod") == nil, "a similar folder name is not a match")
check(openNow?.builder(in: "\(realProjects)/web", commands: ["sleep"]) == "sleep", "a build tool working in the project counts as in use")
check(openNow?.builder(in: "\(realProjects)/web") == nil, "an idle shell in the project does not")
holder.terminate()

// Apps start without a locale, so the check has to work without one
unsetenv("LC_ALL"); unsetenv("LANG"); unsetenv("LC_CTYPE")
_ = dir("projects/تجربة/node_modules")
let arabic = Process(); arabic.executableURL = URL(fileURLWithPath: "/bin/sleep"); arabic.arguments = ["30"]
arabic.currentDirectoryURL = URL(fileURLWithPath: "\(projects)/تجربة/node_modules")
try! arabic.run(); usleep(300_000)
let openArabic = OpenFiles.snapshot()
check(openArabic?.holder(of: "\(projects)/تجربة/node_modules") == "sleep", "a folder with an Arabic name counts as in use")
check(openArabic?.holder(of: "\(projects)/تجربة/NODE_MODULES") == "sleep", "so does the same folder spelled in another case")
arabic.terminate()
check(OpenFiles.unescaped(#"/a\\b/\xe2\x80\x8f\xd8\xb9"#) == "/a\\b/\u{200F}ع", "paths that lsof escapes are read back")
_ = dir("projects/a\\b\u{200F}/node_modules"); write("projects/a\\b\u{200F}/package-lock.json", "{}")
let odd = Process(); odd.executableURL = URL(fileURLWithPath: "/bin/sleep"); odd.arguments = ["30"]
odd.currentDirectoryURL = URL(fileURLWithPath: "\(projects)/a\\b\u{200F}/node_modules"); try! odd.run(); usleep(300_000)
check(OpenFiles.snapshot()?.holder(of: "\(projects)/a\\b\u{200F}/node_modules") == "sleep", "a folder with a backslash and a hidden mark counts as in use")
odd.terminate()

_ = dir("projects/swift/.build"); write("projects/swift/Package.swift", "")
check(artifact("swift/.build") == nil, "a Swift build folder without Package.resolved is refused")
_ = dir("projects/swap/old"); let before = DiskMapScanner.FileIdentity("\(projects)/swap/old")
rename("\(projects)/swap/old", "\(projects)/swap/aside"); _ = dir("projects/swap/old")
check(before != nil && before != DiskMapScanner.FileIdentity("\(projects)/swap/old"), "a folder that took another's place is noticed")

// MARK: What counts as a model
func isModel(_ name: String, _ size: Int) -> Bool { ModelLibrary.isModelFile("/x/\(name)", size: size) }
check(["a.onnx", "a.gguf", "a.SafeTensors"].allSatisfy { isModel($0, 10) } && ["w.pt", "saved_model.pb", "pytorch_model.bin", "ggml-base.bin"].allSatisfy { isModel($0, 8_000) } && isModel("w.pth", 5_000_000), "model files are recognised")
_ = dir("pth"); write("pth/_virtualenv.pth", "import _virtualenv\n"); fm.createFile(atPath: "\(root)/pth/tiny.pth", contents: Data([0x50, 0x4B, 3, 4]))
check(!ModelLibrary.isModelFile("\(root)/pth/_virtualenv.pth", size: 19) && ModelLibrary.isModelFile("\(root)/pth/tiny.pth", size: 4), "a small .pth is judged by its content")
check(!isModel("pt.js", 700) && !isModel("index.bin", 5_000_000) && !isModel("schema.pb", 700), "translations and other binaries are not models")
check(ModelLibrary.isModelFile("/x/Net.mlmodelc", size: 96, isFolder: true), "a compiled Core ML model is recognised")

// MARK: What counts as an MCP server
func mcp(_ exe: String, _ args: String) -> String? { SystemMetrics.classifyMCP(executable: exe, args: args)?.name }
check(mcp("/opt/homebrew/bin/node", "node /Users/x/.npm/_npx/1/node_modules/.bin/playwright-mcp") == "playwright-mcp"
    && mcp("/opt/homebrew/bin/node", "npm exec @playwright/mcp@latest") == "playwright-mcp"
    && mcp("/opt/homebrew/bin/uv", "/opt/homebrew/bin/uv tool uvx blender-mcp") == "blender-mcp"
    && mcp("/opt/homebrew/bin/python3.13", "python /Users/x/.cache/uv/a/bin/blender-mcp") == "blender-mcp"
    && mcp("/opt/homebrew/bin/uv", "uv --directory /x/blender-mcp run main.py") == "blender-mcp"
    && mcp("/opt/homebrew/bin/node", "npx -y chrome-devtools-mcp@latest --headless") == "chrome-devtools-mcp"
    && mcp("/opt/homebrew/bin/node", "node /Users/x/Library/Application Support/Claude/Claude Extensions/pdf/mcp-pdf-server/index.js --stdio") == "pdf-viewer"
    && mcp("/opt/homebrew/bin/node", "node /x/node_modules/.bin/rea mcp") == "rea-agents"
    && mcp("/Applications/C.app/Contents/MacOS/SkyComputerUseClient", "/Applications/C.app/Contents/MacOS/SkyComputerUseClient mcp") == "computer-use", "real servers are recognised")
check(mcp("/opt/homebrew/bin/python3.13", "python train.py --output /tmp/blender-mcp") == nil
    && mcp("/opt/homebrew/bin/python3.13", "python3 -m pytest tests/blender-mcp/test_api.py") == nil
    && mcp("/opt/homebrew/bin/python3.13", "/Users/x/dev/blender-mcp/.venv/bin/python -m pytest") == nil
    && mcp("/opt/homebrew/bin/uv", "uv run --directory /x/blender-mcp pytest") == nil
    && mcp("/opt/homebrew/bin/node", "npm exec vitest tests/blender-mcp") == nil
    && mcp("/opt/homebrew/bin/node", "node /usr/local/bin/serve /tmp/blender-mcp") == nil
    && mcp("/x/blender-mcp/node_modules/esbuild/bin/esbuild", "/x/blender-mcp/node_modules/esbuild/bin/esbuild --watch") == nil
    && mcp("/usr/bin/vim", "vim /Users/x/dev/blender-mcp/README.md") == nil
    && mcp("/usr/bin/tail", "tail -f blender-mcp.log") == nil
    && mcp("/usr/bin/git", "git clone https://example.com/blender-mcp") == nil, "a program that only mentions a server is not one")
check(SystemMetrics.commandLine(comm: "npm", args: "exec @playwr npm exec @playwright/mcp@latest") == "npm exec @playwright/mcp@latest"
    && SystemMetrics.commandLine(comm: "node", args: "node /x/y.js") == "node /x/y.js", "npm's rewritten title is read correctly")
check(SystemMetrics.classifyMCP(executable: "/opt/homebrew/bin/node", args: "node /a/.bin/playwright-mcp --token abc")?.command == "node .bin/playwright-mcp", "the confirmation never shows arguments, which can hold keys")

// MARK: App caches
let caches = "\(CleanerEngine.homeDir)/Library/Caches"
check(!CleanerEngine.isAppCachePath("\(caches)/com.apple.Safari"), "Apple caches are left alone")
check(!CleanerEngine.isAppCachePath("\(caches)/com.anthropic.claudefordesktop"), "Claude caches are left alone")
check(!CleanerEngine.isAppCachePath("\(caches)/com.t3tools.t3code.ShipIt"), "T3 Code caches are left alone")
check(!CleanerEngine.isAppCachePath("\(caches)"), "the Caches folder itself is never a target")
check(!CleanerEngine.isAppCachePath("\(caches)/a/b") && !CleanerEngine.isAppCachePath("\(caches)/../Mail"), "only direct children of Caches qualify")
check(CleanerEngine.isAppCachePath("\(caches)/com.example.app"), "an ordinary app cache qualifies")
check(CleanerEngine.buildTargets().filter(\.includeInAutoClean).allSatisfy { $0.restoreCommand == nil && !$0.isProject && $0.id != "app_caches" },
      "nothing that needs a command to restore is cleaned automatically")

// MARK: Real deletions, inside the throwaway home folder
@MainActor func home(_ p: String, _ text: String = "data") {
    let full = "\(fakeHomePath)/\(p)"
    try! fm.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try! text.write(toFile: full, atomically: true, encoding: .utf8)
}
func exists(_ p: String) -> Bool { FileManager.default.fileExists(atPath: "\(fakeHomePath)/\(p)") }
home("dev/site it's/package-lock.json", "{}"); home("dev/site it's/node_modules/a/index.js"); home("dev/site it's/out/film.mp4"); home("dev/site it's/src/main.js")
home("dev/loose/node_modules/a/index.js")
home("my-slide/yarn.lock"); home("my-slide/node_modules/b.js")
home("Documents/old/package-lock.json"); home("Documents/old/node_modules/c.js")
home("Library/Caches/com.example.app/blob"); home("Library/Caches/com.apple.thing/blob"); home("Library/Caches/com.anthropic.claude/blob")
home(".cache/huggingface/hub/model.bin"); home(".cache/other-tool/venv/python")

home("Library/Caches/com.example.voice/weights.gguf")
home("dev/ml/package-lock.json", "{}"); home("dev/ml/node_modules/@huggingface/transformers/.cache/m/model.onnx")
home("dev/packaged/package-lock.json", "{}"); home("dev/packaged/node_modules/vad/silero.onnx")

home("dev/env/package-lock.json", "{}"); home("dev/env/node_modules/tool/venv/pyvenv.cfg"); home("dev/env/node_modules/tool/venv/_virtualenv.pth")
home("dev/hidden/package-lock.json", "{}"); home("dev/hidden/node_modules/x/secret/file.txt"); chmod("\(fakeHomePath)/dev/hidden/node_modules/x/secret", 0)
home(".cache/hyperframes/tool/pyvenv.cfg"); home("Library/Caches/MyExports/final.mp4"); home("Library/Caches/com.example.studio/env/pyvenv.cfg")

let scannedTargets = CleanerEngine.scanTargets()
let modelProject = scannedTargets.first { $0.id.hasSuffix("dev/ml/node_modules") }
check(modelProject?.containsModels == true && modelProject?.isBlocked == true, "node_modules holding downloaded models is blocked")
check(scannedTargets.first { $0.id.hasSuffix("dev/packaged/node_modules") }?.containsModels == true, "so is one with a model shipped inside a package")
let venv = scannedTargets.first { $0.id.hasSuffix("dev/env/node_modules") }
check(venv?.containsEnvironment == true && venv?.isBlocked == true && venv?.containsModels == false, "node_modules holding a Python environment is blocked, and its .pth files are not models")
let hidden = scannedTargets.first { $0.id.hasSuffix("dev/hidden/node_modules") }
check(hidden?.isUnreadable == true && hidden?.isBlocked == true, "a folder that cannot be read in full is blocked")
let appCachePaths = scannedTargets.first { $0.id == "app_caches" }?.paths ?? []
check(appCachePaths == ["\(fakeHomePath)/Library/Caches/com.example.app"], "the app cache target lists only what it would delete")
let projectIDs = scannedTargets.filter { $0.isProject && !$0.isBlocked }.map(\.id)
check(projectIDs.count == 2, "finds the two projects with lock files, not the loose one or the one in Documents")
check(scannedTargets.filter { $0.isProject || $0.id == "app_caches" || $0.restoreCommand != nil }.allSatisfy { !$0.defaultSelected }, "nothing new is selected in advance")

let preview = CleanerEngine.clean(targetIDs: Set(projectIDs), dryRun: true, language: .en)
check(preview.cleanedNames.count == 2 && exists("my-slide/node_modules/b.js"), "a dry run deletes nothing")

let forged = CleanerEngine.clean(targetIDs: ["project:\(fakeHomePath)/dev/site it's/out", "project:\(fakeHomePath)/Documents/old/node_modules", "project:\(fakeHomePath)/dev/loose/node_modules"], language: .en)
check(forged.cleanedNames.isEmpty && exists("dev/site it's/out/film.mp4") && exists("Documents/old/node_modules/c.js") && exists("dev/loose/node_modules/a/index.js"),
      "forged IDs delete nothing")

// Between the confirmation and the deletion another app closes, and its cache would now qualify
home("Library/Caches/com.example.later/blob")
check(scannedTargets.first { $0.id == "hyperframes_cache" }?.isBlocked == true, "a Python environment protects the older targets too")
let real2 = CleanerEngine.clean(targetIDs: Set(projectIDs).union(["app_caches"]),
                                confirmed: Dictionary(uniqueKeysWithValues: scannedTargets.map { ($0.id, $0.paths) }), language: .en)
check(exists("Library/Caches/com.example.later/blob"), "a cache the user never saw in the confirmation stays")
check(exists("Library/Caches/MyExports/final.mp4"), "a folder in Caches that is not named after an app stays")
check(exists("Library/Caches/com.example.studio/env/pyvenv.cfg"), "an app cache holding a Python environment stays")
check(real2.errors.isEmpty && !exists("dev/site it's/node_modules") && !exists("my-slide/node_modules"), "selected dependencies are deleted")
check(exists("dev/site it's/out/film.mp4") && exists("dev/site it's/src/main.js") && exists("dev/site it's/package-lock.json"), "output, source and lock files stay")
check(!exists("Library/Caches/com.example.app") && exists("Library/Caches/com.apple.thing/blob") && exists("Library/Caches/com.anthropic.claude/blob"),
      "only third-party caches are deleted")
check(exists("Library/Caches/com.example.voice/weights.gguf"), "an app cache holding a model stays while the others go")
let everything = Set(CleanerEngine.buildTargets().map(\.id)).subtracting(["chrome_clones", "blender_clang", "hyperframes_cache", "uv_cache"]).union(scannedTargets.map(\.id)).subtracting(["chrome_clones", "blender_clang", "hyperframes_cache", "uv_cache"]).union(["hf_models"])
_ = CleanerEngine.clean(targetIDs: everything, language: .en)
check(exists(".cache/huggingface/hub/model.bin") && exists("dev/ml/node_modules/@huggingface/transformers/.cache/m/model.onnx") && exists("Library/Caches/com.example.voice/weights.gguf"),
      "selecting every target still deletes no model")
check(exists("dev/packaged/node_modules/vad/silero.onnx") && exists("dev/env/node_modules/tool/venv/pyvenv.cfg") && exists("dev/hidden/node_modules/x"), "nor an environment, nor a folder it could not read")
chmod("\(fakeHomePath)/dev/hidden/node_modules/x/secret", 0o700)
check(!CleanerEngine.buildTargets().contains { $0.paths.contains(where: ModelLibrary.isModelPath) }, "no target points at a model folder")
check(!CleanerEngine.isStrictlyAllowedPath("\(fakeHomePath)/.cache/huggingface/hub", forTargetID: "hf_models"), "the engine refuses model folders by path")
check(exists(".cache/other-tool/venv/python"), "tools in ~/.cache that MacPulse does not know stay")
check(real2.restoreLines.contains("cd '\(fakeHomePath)/dev/site it'\\''s' && npm ci"), "the restore command survives a quote in the folder name")
check(CleanerEngine.readRecentLogRecords(limit: 80).contains { $0.restore?.count == 2 }, "restore commands are kept in the log")
let old = #"{"timestamp":"t","mode":"MANUAL","estimatedFreedBytes":1,"actualDiskDeltaBytes":1,"cleaned":[],"skipped":[],"errors":[]}"#
check((try? JSONDecoder().decode(CleanLogRecord.self, from: Data(old.utf8))) != nil, "log records from 2.1 still open")

// MARK: Classification
check(SystemMetrics.appBundle(inExecutablePath: "/Applications/Google Chrome.app/Contents/Frameworks/H.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/x")?.name == "Google Chrome",
      "helpers roll up to the outer app")
check(SystemMetrics.appBundle(inExecutablePath: "/usr/bin/login") == nil, "plain executables are not apps")

chmod("\(root)/locked/wt/.git", 0o600)
try? fm.removeItem(atPath: root)
print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) failed.")
exit(failures == 0 ? 0 : 1)
