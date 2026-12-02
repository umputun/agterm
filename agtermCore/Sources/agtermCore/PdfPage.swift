import Foundation

/// PdfPage is a PDF file shown in the page's own web view: its checked bytes are served to that page alone, with
/// no file grant or bridge.
public enum PdfPage {
    /// extensions lists the local file extensions a click opens as a pdf page.
    public static let extensions: Set<String> = ["pdf"]
    /// maxBytes bounds the file a page reads.
    public static let maxBytes = 64 << 20
    /// mimeType is what the page's scheme handler and a remote origin serve the file as.
    public static let mimeType = "application/pdf"
    /// signature is the header a PDF file starts with; `isPdf` checks it at offset 0, so a file that merely
    /// contains it elsewhere is refused.
    private static let signature = Data("%PDF-".utf8)

    /// Failure is why a file cannot open as a pdf page.
    public enum Failure: Error, Sendable, Equatable, CustomStringConvertible {
        case unreadable(String)
        case tooLarge(String)
        case notPdf(String)

        public var description: String {
            switch self {
            case .unreadable(let path): "unreadable pdf file: \(path)"
            case .tooLarge(let path): "pdf file too large (over \(PdfPage.maxBytes >> 20) MB): \(path)"
            case .notPdf(let path): "not a pdf file: \(path)"
            }
        }
    }

    /// isPdf says whether `data` starts with `signature`.
    public static func isPdf(_ data: Data) -> Bool {
        data.starts(with: signature)
    }

    /// read returns the whole file at `path` once it passes `check`'s rules, through one descriptor.
    public static func read(path: String) -> Result<Data, Failure> {
        switch BoundedFile.read(path: path, maxBytes: maxBytes) {
        case .failure(.tooLarge): return .failure(.tooLarge(path))
        case .failure(.unreadable): return .failure(.unreadable(path))
        case .success(let data): return isPdf(data) ? .success(data) : .failure(.notPdf(path))
        }
    }

    /// check decides whether `path` can open as a page, reading only its signature through the descriptor whose
    /// size it judged.
    public static func check(path: String) -> Result<Void, Failure> {
        switch BoundedFile.readPrefix(path: path, count: signature.count, maxBytes: maxBytes) {
        case .failure(.tooLarge): return .failure(.tooLarge(path))
        case .failure(.unreadable): return .failure(.unreadable(path))
        case .success(let prefix): return prefix.map(isPdf) == true ? .success(()) : .failure(.notPdf(path))
        }
    }
}
