import Foundation
import PDFKit
import Vision
import UIKit
import zlib

struct JournalDocumentPage: Codable, Equatable, Sendable {
    let number: Int
    let text: String
}

enum JournalDocumentError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

/// All extraction is on a separate actor. No network, model, external XML entity or embedded link is opened.
actor JournalDocumentReader {
    static let supportedExtensions = ["pdf", "docx", "txt", "rtf"]
    static let maximumBytes = 25 * 1024 * 1024

    func read(_ url: URL, progress: @escaping @Sendable (Int, Int) async -> Void) async throws -> [JournalDocumentPage] {
        try Task.checkCancellation()
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= Self.maximumBytes else { throw JournalDocumentError.message("This file is larger than 25 MB. Choose a smaller file.") }
        switch url.pathExtension.lowercased() {
        case "pdf":
            guard let document = PDFDocument(data: data) else { throw JournalDocumentError.message("This PDF could not be opened.") }
            guard !document.isLocked else { throw JournalDocumentError.message("This PDF is password protected. Choose an unlocked copy.") }
            guard document.pageCount <= 500 else { throw JournalDocumentError.message("Choose a PDF with 500 pages or fewer.") }
            var result: [JournalDocumentPage] = []
            for index in 0..<document.pageCount {
                try Task.checkCancellation()
                guard let page = document.page(at: index) else { throw JournalDocumentError.message("A PDF page could not be read.") }
                var text = page.string ?? ""
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let bounds = page.bounds(for: .mediaBox)
                    guard bounds.width > 0, bounds.height > 0 else { throw JournalDocumentError.message("A PDF page has an invalid size.") }
                    let scale = min(2, 1600 / max(bounds.width, bounds.height))
                    let image = page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
                    if let cgImage = image.cgImage {
                        let request = VNRecognizeTextRequest()
                        request.recognitionLevel = .accurate
                        request.usesLanguageCorrection = false
                        try VNImageRequestHandler(cgImage: cgImage).perform([request])
                        text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                    }
                }
                result.append(.init(number: index + 1, text: text))
                await progress(index + 1, document.pageCount)
            }
            guard result.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                throw JournalDocumentError.message("No readable text was found. Try a clearer scan or another file.")
            }
            return result
        case "docx":
            let xml = try WordDocumentText.documentXML(in: data)
            let parser = WordDocumentText()
            let text = try parser.read(xml)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw JournalDocumentError.message("No readable text was found in this Word file.") }
            await progress(1, 1)
            return [.init(number: 1, text: text)]
        case "txt":
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw JournalDocumentError.message("This text file could not be read. Save it as UTF-8 text and try again.")
            }
            await progress(1, 1)
            return [.init(number: 1, text: text)]
        case "rtf":
            let value = try NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
            guard !value.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw JournalDocumentError.message("No readable text was found in this file.") }
            await progress(1, 1)
            return [.init(number: 1, text: value.string)]
        default: throw JournalDocumentError.message("Choose a PDF, Word (.docx), text or RTF file. Older .doc files need to be saved as .docx first.")
        }
    }
}

/// Bounded ZIP member reading, rather than unzipping arbitrary paths or adding a document conversion service.
final class WordDocumentText: NSObject, XMLParserDelegate {
    private var text = ""
    private var insideText = false
    func read(_ data: Data) throws -> String {
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = true
        parser.delegate = self
        guard parser.parse() else { throw JournalDocumentError.message("This Word document is damaged or unsupported.") }
        return text
    }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        if name == "t" { insideText = true }
        if name == "tab" { text += "\t" }
        if name == "br" || name == "cr" { text += "\n" }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { if insideText {
            if text.utf8.count + string.utf8.count > 4 * 1024 * 1024 { parser.abortParsing(); return }
            text += string
        } }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "t" { insideText = false }
        if name == "p" || name == "tr" { text += "\n" }
        if name == "tc" { text += "\t" }
    }
    static func documentXML(in data: Data) throws -> Data {
        func bad() -> JournalDocumentError { .message("This Word document is damaged, encrypted or unsupported.") }
        func u16(_ n: Int) throws -> Int {
            guard n >= 0, n + 2 <= data.count else { throw bad() }
            return Int(data[n]) | Int(data[n + 1]) << 8
        }
        func u32(_ n: Int) throws -> Int { try u16(n) | u16(n + 2) << 16 }
        guard data.count >= 22 else { throw bad() }
        let lower = max(0, data.count - 65557)
        guard let end = stride(from: data.count - 22, through: lower, by: -1).first(where: { (try? u32($0)) == 0x06054b50 }) else { throw bad() }
        let count = try u16(end + 10)
        guard count <= 4096, try u16(end + 4) == 0, try u16(end + 6) == 0 else { throw bad() }
        var cursor = try u32(end + 16)
        for _ in 0..<count {
            guard try u32(cursor) == 0x02014b50 else { throw bad() }
            let nameLength = try u16(cursor + 28), extraLength = try u16(cursor + 30), commentLength = try u16(cursor + 32)
            guard cursor + 46 + nameLength <= data.count else { throw bad() }
            let name = String(data: data.subdata(in: cursor + 46..<cursor + 46 + nameLength), encoding: .utf8)
            if name == "word/document.xml" {
                guard try u16(cursor + 8) & 1 == 0 else { throw bad() }
                let method = try u16(cursor + 10), compressed = try u32(cursor + 20), size = try u32(cursor + 24), offset = try u32(cursor + 42)
                guard size > 0, size <= 20 * 1024 * 1024, compressed <= data.count, try u32(offset) == 0x04034b50 else { throw bad() }
                let start = try offset + 30 + u16(offset + 26) + u16(offset + 28)
                guard start >= 0, start <= data.count, compressed <= data.count - start else { throw bad() }
                let packed = data.subdata(in: start..<start + compressed)
                if method == 0 { guard packed.count == size else { throw bad() }; return packed }
                guard method == 8 else { throw bad() }
                var output = Data(count: size)
                var stream = z_stream()
                guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw bad() }
                defer { inflateEnd(&stream) }
                let status: Int32 = output.withUnsafeMutableBytes { out in
                    packed.withUnsafeBytes { input in
                        stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
                        stream.avail_in = uInt(packed.count)
                        stream.next_out = out.bindMemory(to: Bytef.self).baseAddress
                        stream.avail_out = uInt(size)
                        return inflate(&stream, Z_FINISH)
                    }
                }
                guard status == Z_STREAM_END, stream.total_out == size else { throw bad() }
                return output
            }
            cursor += 46 + nameLength + extraLength + commentLength
        }
        throw bad()
    }
}
