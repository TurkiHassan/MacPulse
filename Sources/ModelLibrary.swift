import Foundation
import Darwin

struct ModelFolder: Identifiable, Sendable {
    let name: String
    let path: String
    let bytes: UInt64

    var id: String { path }
}

/// AI models are shown with their size and never deleted. Local scripts read them straight from disk,
/// so a model that "can be downloaded again" still breaks them the moment it is gone.
enum ModelLibrary {
    private static let folders: [(name: String, path: String)] = [
        ("Hugging Face", ".cache/huggingface"),
        ("PyTorch", ".cache/torch"),
        ("Whisper", ".cache/whisper"),
        ("Ollama", ".ollama/models"),
        ("LM Studio", ".lmstudio/models"),
        ("LM Studio", ".cache/lm-studio/models"),
        ("Piper", ".piper"),
        ("rembg", ".rembg/models"),
        ("u2net", ".u2net"),
        ("T3 Code", ".t3/userdata/speech/models")
    ]

    private static let pathMarkers = ["huggingface", "/torch", "whisper", "ollama", "lmstudio", "lm-studio", "/.piper", "/.rembg", "/.u2net", "/models"]
    private static let extensions = ["safetensors", "gguf", "ggml", "ckpt", "onnx", "tflite", "mlmodel", "keras", "nemo", "pt", "h5"]
    private static let folderExtensions = ["mlmodelc", "mlpackage"]

    static func isModelPath(_ path: String) -> Bool {
        // Only the part inside the home folder counts, and a project may well be named after a model tool
        let home = CleanerEngine.homeDir
        let lower = (path.hasPrefix(home + "/") ? String(path.dropFirst(home.count)) : path).lowercased()
        guard !lower.contains("/node_modules"), !lower.hasSuffix("/pods"), !lower.hasSuffix("/.build"), !lower.hasSuffix("/target") else { return false }
        return pathMarkers.contains { lower.contains($0) }
    }

    /// Model weights, wherever they are, even inside a package that a command brings back.
    /// Takes a C string: it runs once per file.
    static func isModelFile(_ path: UnsafePointer<CChar>, size: Int, isFolder: Bool = false) -> Bool {
        guard let dot = strrchr(path, 46) else { return false }
        func matches(_ list: [String]) -> Bool { list.contains { strcasecmp(dot + 1, $0) == 0 } }
        if isFolder { return matches(folderExtensions) }
        if matches(extensions) { return true }
        if matches(["pth"]) { return size >= 65_536 || startsLikeWeights(path) }
        guard matches(["bin", "pb"]) else { return false }
        let name = (String(cString: path) as NSString).lastPathComponent.lowercased()
        return ["model", "ggml", "weight", "graph"].contains { name.contains($0) }
    }

    /// Every Python environment has small `.pth` text files that only list folders. PyTorch writes a zip or a pickle.
    private static func startsLikeWeights(_ path: UnsafePointer<CChar>) -> Bool {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return true }
        defer { close(fd) }
        var head: [UInt8] = [0, 0]
        guard read(fd, &head, 2) == 2 else { return false }
        return head == [0x50, 0x4B] || head[0] == 0x80
    }

    static func installed(home: String = CleanerEngine.homeDir) -> [ModelFolder] {
        folders.compactMap { folder in
            let path = "\(home)/\(folder.path)"
            guard let bytes = DiskMapScanner.allocatedSize(of: path), bytes >= 1_048_576 else { return nil }
            return ModelFolder(name: folder.name, path: path, bytes: bytes)
        }.sorted { $0.bytes > $1.bytes }
    }
}
