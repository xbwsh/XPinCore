import Foundation

/// Read-only OOXML reader. Resolve worksheet names through workbook relationships.
/// Never unpack paths from the archive into the filesystem or run workbook code.
final class AnalysisWorkbook {
    struct Sheet { let name, member: String }
    private let file: URL
    private var budget = 1_200 * 1_024 * 1_024
    private var strings: [String] = []
    private var percentStyles = Set<Int>()
    private(set) var sheets: [Sheet] = []

    init(_ file: URL) throws {
        self.file = file
        let index = SheetXML()
        try index.read(member("xl/workbook.xml", limit: 2 << 20))
        try index.read(member("xl/_rels/workbook.xml.rels", limit: 2 << 20))
        guard (1...128).contains(index.names.count) else { throw AnalysisError("工作表数量异常") }
        for (name, id) in index.names {
            guard let target = index.relationships[id] else { continue }
            let path = target.hasPrefix("/xl/") ? String(target.dropFirst()) : "xl/" + target
            guard path.range(of: #"^xl/worksheets/[a-zA-Z0-9_-]+\.xml$"#, options: .regularExpression) != nil,
                  !sheets.contains(where: { $0.member == path }) else { throw AnalysisError("工作表路径无效") }
            sheets.append(Sheet(name: name, member: path))
        }
        if index.hasSharedStrings {
            let table = SheetXML()
            try table.read(member("xl/sharedStrings.xml", limit: 96 << 20))
            strings = table.strings
        }
        if index.hasStyles {
            let styles = SheetXML()
            try styles.read(member("xl/styles.xml", limit: 8 << 20))
            percentStyles = styles.percentStyles
        }
    }

    func rows(in sheet: Sheet, receive: @escaping ([String]) throws -> Void) throws {
        try Task.checkCancellation()
        let reader = SheetXML()
        reader.strings = strings
        reader.percentStyles = percentStyles
        reader.receive = receive
        try reader.read(member(sheet.member, limit: 480 << 20))
    }

    private func member(_ name: String, limit: Int) throws -> Data {
        // -p writes a single whitelisted member to stdout, including with spaces in the path.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", file.path, name]
        process.environment = ["LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        defer {
            try? pipe.fileHandleForReading.close()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        var data = Data()
        while let block = try pipe.fileHandleForReading.read(upToCount: 256 * 1024), !block.isEmpty {
            try Task.checkCancellation()
            budget -= block.count
            guard budget >= 0, data.count + block.count <= limit else {
                throw AnalysisError("工作表解压后过大，请分段导入或直接使用本地记录")
            }
            data.append(block)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0, !data.isEmpty else {
            throw AnalysisError("无法读取工作簿，请检查文件是否损坏或加密")
        }
        return data
    }
}

/// SAX callbacks keep only the current row, including sparse and inline cells.
/// Do not allocate a rectangular array based on a potentially huge dimension.
private final class SheetXML: NSObject, XMLParserDelegate {
    var names: [(String,String)] = []
    var relationships: [String:String] = [:]
    var hasSharedStrings = false, hasStyles = false
    var percentStyles = Set<Int>()
    private var percentFormats: Set<Int> = [9, 10]
    private var inCellFormats = false, cellPercent = false
    private var formatIndex = 0
    var strings: [String] = []
    var receive: (([String]) throws -> Void)?
    private var cells: [String] = []
    private var value = "", type = ""
    private var collecting = false, inCell = false, inString = false
    private var column = 0, rowCount = 0, rowBytes = 0
    private var failure: Error?

    func read(_ data: Data) throws {
        guard data.range(of: Data("<!DOCTYPE".utf8)) == nil,
              !data.prefix(128).contains(0) else { throw AnalysisError("不支持该工作簿的 XML 格式") }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = self
        let success = parser.parse()
        if let failure { throw failure }
        guard success else { throw AnalysisError("工作表 XML 内容损坏") }
    }

    private func stop(_ parser: XMLParser, _ error: Error = AnalysisError("工作表行或单元格超出安全范围")) {
        failure = error
        parser.abortParsing()
    }

    // An actual percent format scales the stored fraction. A literal percent
    // sign in a quoted label or after a backslash does not.
    private func usesPercent(_ code: String) -> Bool {
        var literal = false, escaped = false
        for c in code {
            if escaped { escaped = false; continue }
            if c == "\"" { literal.toggle(); continue }
            if literal { continue }
            if c == "\\" || c == "_" || c == "*" { escaped = true }
            if c == "%" { return true }
            if c == ";" { break }
        }
        return false
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes a: [String : String]) {
        switch element {
        case "sheet":
            if let name = a["name"], let id = a["r:id"] { names.append((name, id)) }
        case "Relationship":
            guard a["TargetMode"] != "External" else { return }
            if a["Type"]?.hasSuffix("/sharedStrings") == true { hasSharedStrings = true }
            if a["Type"]?.hasSuffix("/styles") == true { hasStyles = true }
            if let id = a["Id"], let path = a["Target"], a["Type"]?.hasSuffix("/worksheet") == true {
                relationships[id] = path
            }
        case "numFmt":
            if let id = a["numFmtId"].flatMap(Int.init), let code = a["formatCode"], usesPercent(code) {
                percentFormats.insert(id)
            }
        case "cellXfs": inCellFormats = true
        case "xf" where inCellFormats:
            if let id = a["numFmtId"].flatMap(Int.init), percentFormats.contains(id) {
                percentStyles.insert(formatIndex)
            }
            formatIndex += 1
        case "si": inString = true; value = ""
        case "row":
            if Task.isCancelled { return stop(parser, CancellationError()) }
            rowCount += 1
            guard rowCount <= 1_048_576 else { return stop(parser) }
            cells.removeAll(keepingCapacity: true)
            rowBytes = 0
        case "c":
            inCell = true
            value = ""
            type = a["t"] ?? "n"
            cellPercent = !percentStyles.isEmpty && type == "n" && percentStyles.contains(a["s"].flatMap(Int.init) ?? 0)
            column = cells.count
            if let ref = a["r"] {
                var n = 0
                for byte in ref.utf8 {
                    if byte < 65 || byte > 90 { break }
                    n = n * 26 + Int(byte - 64)
                    if n > 16_384 { return stop(parser) }
                }
                if n > 0 { column = n - 1 }
            }
            guard column < 16_384 else { return stop(parser) }
        case "v": collecting = inCell
        case "t": collecting = inCell || inString
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if collecting {
            guard value.utf8.count + string.utf8.count <= 131_072 else { return stop(parser) }
            value += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        switch element {
        case "v", "t": collecting = false
        case "cellXfs": inCellFormats = false
        case "si":
            guard strings.count < 1_048_576 else { return stop(parser) }
            strings.append(value)
            inString = false
        case "c":
            defer { inCell = false }
            if type == "s" {
                guard let index = Int(value), strings.indices.contains(index) else { return stop(parser, AnalysisError("共享字符串索引无效")) }
                value = strings[index]
            }
            if type == "e" || type == "b" { value = "" }
            if value.isEmpty { return }
            if cellPercent, let number = Double(value) { value = String(number * 100) + "%" }
            rowBytes += value.utf8.count
            guard rowBytes <= 4 << 20 else { return stop(parser) }
            if cells.count <= column { cells.append(contentsOf: repeatElement("", count: column + 1 - cells.count)) }
            cells[column] = value
        case "row":
            if !cells.isEmpty {
                do { try receive?(cells) } catch { stop(parser, error) }
            }
        default: break
        }
    }
}
