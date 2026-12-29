import Foundation

public enum AnalysisImport {
    public static func read(_ url: URL, kind: AnalysisKind) throws -> AnalysisRun {
        try Task.checkCancellation()
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        let ext = url.pathExtension.lowercased()
        guard attributes.isRegularFile == true, let size = attributes.fileSize, size > 0 else {
            throw AnalysisError("文件为空或无法读取")
        }
        guard size <= (ext == "xlsx" ? 256 : 96) << 20 else {
            throw AnalysisError("文件过大，请分段导入或直接使用本地记录")
        }
        switch ext {
        case "xlsx":
            let book = try AnalysisWorkbook(url)
            let name = url.deletingPathExtension().lastPathComponent
            if kind == .performance { return try PerformanceTable.workbook(book, name: name) }
            for sheet in book.sheets where !sheet.name.hasPrefix("@FrameInfo") {
                let table = ChargingTable(name: name)
                try book.rows(in: sheet, receive: table.read)
                if table.recognized { return try table.result() }
            }
            throw AnalysisError("未找到带时间的电量或 USB 测量列")
        case "csv", "tsv":
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let text: String?
            if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
                text = String(data: data, encoding: .utf16)
            } else {
                let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
                text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: gb)
            }
            guard let text, !text.utf8.contains(0) else { throw AnalysisError("无法识别文本编码，请另存为 UTF-8 CSV") }
            return try delimited(text, name: url.deletingPathExtension().lastPathComponent, kind: kind)
        default: throw AnalysisError("支持 XLSX、CSV 和 TSV 格式")
        }
    }

    static func delimited(_ source: String, name: String, kind: AnalysisKind) throws -> AnalysisRun {
        let data = source.drop(while: { $0 == "\u{feff}" })
        let first = data.prefix(4096).prefix(while: { !$0.isNewline })
        let separator: Character = first.contains("\t") ? "\t" : first.contains(";") && !first.contains(",") ? ";" : ","
        let perf = PerformanceTable(name: name)
        let charge = ChargingTable(name: name)
        var fields: [String] = [], field = ""
        var quoted = false, closed = false
        var lines = 0
        func endCell() throws {
            guard fields.count < 16_384 else { throw AnalysisError("文本列数过多") }
            fields.append(field.trimmingCharacters(in: .whitespacesAndNewlines))
            field = ""
            closed = false
        }
        func endRow() throws {
            try endCell()
            defer { fields.removeAll(keepingCapacity: true) }
            if fields.allSatisfy(\.isEmpty) { return }
            lines += 1
            guard lines <= 2_000_000 else { throw AnalysisError("文本行数过多，请分段导入") }
            if lines % 256 == 0 { try Task.checkCancellation() }
            if kind == .performance { try perf.read(fields) }
            else { try charge.read(fields) }
        }
        for char in data {
            if char == "\"" && (quoted || closed || field.isEmpty) {
                if quoted { quoted = false; closed = true }
                else {
                    if closed { field.append("\"") }
                    quoted = true
                    closed = false
                }
            } else if !quoted && char == separator { try endCell() }
            else if !quoted && char.isNewline { try endRow() }
            else {
                guard field.utf8.count < 131_072 else { throw AnalysisError("文本字段过长") }
                field.append(char)
            }
        }
        guard !quoted else { throw AnalysisError("CSV 引号未闭合") }
        if !field.isEmpty || !fields.isEmpty { try endRow() }
        return try kind == .performance ? perf.result() : charge.result()
    }
}

extension Array where Element == String {
    func cell(_ index: Int?) -> String {
        guard let index, indices.contains(index) else { return "" }
        return self[index].trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func number(_ index: Int?) -> Double? {
        let raw = cell(index)
        guard !raw.isEmpty, let v = Double(raw.hasSuffix("%") ? String(raw.dropLast()) : raw),
              v.isFinite else { return nil }
        return v
    }
    func column(_ names: String...) -> Int? {
        for key in names { if let i = firstIndex(of: key) { return i } }
        return nil
    }
    var keys: [String] {
        map { name in
            name.lowercased().filter { !$0.isWhitespace && !"_[]()（）".contains($0) }
                .replacingOccurrences(of: "°c", with: "℃")
        }
    }
}
