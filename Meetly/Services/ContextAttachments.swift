import Foundation
import PDFKit
import UniformTypeIdentifiers

/// A file attached as meeting context, read into the question. The command-line tools can only be
/// given whole directories, and giving them a file's folder would expose everything next to it.
nonisolated struct ContextFile: Sendable {
    let path: String
    let text: String
    let isTruncated: Bool
}

/// What a meeting's attached files and folders turn into for one question: folders the tool may
/// read itself, file text for the prompt, and image files sent as images.
struct ContextAttachments {
    var folders: [URL] = []
    var files: [ContextFile] = []
    var images: [ChatImageAttachment] = []
    /// Attached files that couldn't be read as text, an image or a PDF, or didn't fit.
    var unreadable: [String] = []

    var isEmpty: Bool {
        folders.isEmpty && files.isEmpty && images.isEmpty && unreadable.isEmpty
    }

    nonisolated private static let maxCharactersPerFile = 60_000
    nonisolated private static let maxTotalCharacters = 200_000
    nonisolated private static let maxBytesRead = 2_000_000
    private static let maxImages = 5

    static func load(_ urls: [URL]) async -> ContextAttachments {
        var result = ContextAttachments()
        var fileURLs: [URL] = []

        for url in urls {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                result.folders.append(url)
            } else if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
                if result.images.count < maxImages, let image = ClipboardImageReader.attachment(fromImageAt: url) {
                    result.images.append(image)
                } else {
                    result.unreadable.append(url.path)
                }
            } else {
                fileURLs.append(url)
            }
        }

        // PDFs and long files can take a moment, so they're read off the main thread.
        let (files, unreadable) = await Task.detached(priority: .userInitiated) {
            readFiles(fileURLs)
        }.value
        result.files = files
        result.unreadable += unreadable
        return result
    }

    nonisolated private static func readFiles(_ urls: [URL]) -> ([ContextFile], [String]) {
        var files: [ContextFile] = []
        var unreadable: [String] = []
        var budget = maxTotalCharacters

        for url in urls {
            guard budget > 0, let text = readText(url) else {
                unreadable.append(url.path)
                continue
            }
            let limit = min(maxCharactersPerFile, budget)
            let isTruncated = text.count > limit
            let kept = isTruncated ? String(text.prefix(limit)) : text
            budget -= kept.count
            files.append(ContextFile(path: url.path, text: kept, isTruncated: isTruncated))
        }
        return (files, unreadable)
    }

    nonisolated private static func readText(_ url: URL) -> String? {
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true {
            let text = PDFDocument(url: url)?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            return text?.isEmpty == false ? text : nil
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytesRead), !data.isEmpty else { return nil }
        // A NUL byte means a binary file, which would only be noise in a prompt.
        guard !data.contains(0) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
