import Foundation
import Combine

public struct AnalysisRecord: Identifiable {
    public let id: UUID
    let name, subtitle: String
    let date: Date
    let duration: Double
    let revision: String
    let load: @MainActor () async throws -> [AnalysisRun]

    public init(id: UUID, name: String, date: Date, subtitle: String, duration: Double, revision: String,
                load: @escaping @MainActor () async throws -> [AnalysisRun]) {
        self.id = id
        self.name = name
        self.date = date
        self.subtitle = subtitle
        self.duration = duration
        self.revision = "\(duration)-\(revision)"
        self.load = load
    }
}

struct AnalysisItem: Identifiable {
    enum Source: Hashable { case file(URL), history(UUID, String) }
    let source: Source
    let run: AnalysisRun
    let color: Int
    var id: UUID { run.id }
}

extension AnalysisRecord {
    var source: AnalysisItem.Source { .history(id, revision) }
}

@MainActor
public final class AnalysisWorkspace: ObservableObject {
    public let kind: AnalysisKind
    @Published private(set) var items: [AnalysisItem] = []
    @Published private(set) var pending: [AnalysisItem.Source] = []
    @Published private(set) var hidden: Set<UUID> = []
    @Published var issues: [String] = []
    @Published var metric: AnalysisMetric
    @Published var selection: ClosedRange<Double>?
    @Published var zoom: ClosedRange<Double>?
    private var loaders: [AnalysisItem.Source: @MainActor () async throws -> [AnalysisRun]] = [:]
    private var active: Task<Void, Never>?
    private var generation = UUID()

    public init(_ kind: AnalysisKind) {
        self.kind = kind
        metric = kind.metrics[0]
    }

    var visible: [AnalysisItem] { items.filter { !hidden.contains($0.id) } }
    // Regions are independent of phone identities. Keep their statistics out
    // of battery, power and frame comparisons, and vice versa.
    var chartItems: [AnalysisItem] { items.filter { ($0.run.thermal != nil) == metric.isThermal } }
    var chartVisible: [AnalysisItem] { chartItems.filter { !hidden.contains($0.id) } }
    var metrics: [AnalysisMetric] {
        // Keep a hidden group's metric reachable so the user can unhide its legends.
        kind.metrics.filter { m in
            let group = visible.filter { ($0.run.thermal != nil) == m.isThermal }
            return (group.isEmpty ? items : group).contains { $0.run.has(m) }
        }
    }
    var end: Double { visible.map(\.run.duration).max() ?? 0 }
    var commonEnd: Double { chartVisible.map(\.run.duration).min() ?? 0 }
    var viewport: ClosedRange<Double> { zoom ?? 0...max(1, end) }
    var changedRange: Bool { selection != nil || zoom != nil }
    var range: ClosedRange<Double> { selection ?? zoom ?? 0...end }

    func title(for item: AnalysisItem) -> String {
        let matches = items.filter { $0.run.title == item.run.title }
        guard matches.count > 1, let index = matches.firstIndex(where: { $0.id == item.id }) else {
            return item.run.title
        }
        return "\(item.run.title) · \(index + 1)"
    }

    func contains(_ source: AnalysisItem.Source) -> Bool {
        pending.contains(source) || items.contains { $0.source == source }
    }

    func setVisible(_ id: UUID) {
        if !hidden.insert(id).inserted { hidden.remove(id) }
        update()
    }

    func resetRange() {
        if selection != nil { selection = nil }
        if zoom != nil { zoom = nil }
    }

    private func update() {
        let choices = metrics
        if !choices.contains(metric) { metric = choices.first ?? kind.metrics[0] }
        if visible.isEmpty || selection.map({ $0.upperBound > end }) == true ||
            zoom.map({ $0.upperBound > end }) == true { resetRange() }
    }

    func toggle(_ record: AnalysisRecord) {
        if contains(record.source) { remove(record.source) }
        else { enqueue(record.source, load: record.load) }
    }

    func importFiles(_ inputs: [URL]) {
        let kind = self.kind
        for file in inputs {
            let source = AnalysisItem.Source.file(file.standardizedFileURL)
            guard !contains(source) else {
                issues.append("\(file.lastPathComponent) 已在对比中")
                continue
            }
            enqueue(source) {
                let task = Task.detached(priority: .userInitiated) { try AnalysisImport.read(file, kind: kind) }
                return try await withTaskCancellationHandler(operation: { [try await task.value] },
                                                             onCancel: { task.cancel() })
            }
        }
    }

    // Keep at most one large file being decoded. Cancellation also invalidates
    // work already in SQLite/JSON queues even if a reader is slow to return.
    private func enqueue(_ source: AnalysisItem.Source, load: @escaping @MainActor () async throws -> [AnalysisRun]) {
        loaders[source] = load
        pending.append(source)
        loadNext()
    }

    private func loadNext() {
        guard active == nil, let key = pending.first, let load = loaders[key] else { return }
        let token = UUID()
        generation = token
        active = Task { [weak self] in
            let result: Result<[AnalysisRun], Error>
            do {
                try Task.checkCancellation()
                result = .success(try await load())
            } catch { result = .failure(error) }
            guard let self, self.generation == token, !Task.isCancelled else { return }
            self.complete(key, result)
        }
    }

    private func complete(_ key: AnalysisItem.Source, _ result: Result<[AnalysisRun], Error>) {
        active = nil
        pending.removeAll { $0 == key }
        loaders[key] = nil
        switch result {
        case .success(let runs):
            for run in runs where run.kind == kind {
                let used = Set(items.map(\.color))
                let color = (0...items.count).first { !used.contains($0) } ?? items.count
                items.append(AnalysisItem(source: key, run: run, color: color))
            }
            update()
        case .failure(let error):
            let label: String
            switch key {
            case .file(let url): label = url.lastPathComponent
            case .history: label = "本地记录"
            }
            issues.append("\(label) · \(error.localizedDescription)")
        }
        loadNext()
    }

    func reconcile(_ records: [AnalysisRecord]) {
        let current = Set(records.map(\.source))
        let sources = Set(items.map(\.source) + pending)
        for key in sources where !current.contains(key) {
            if case .history = key { remove(key) }
        }
    }

    func remove(_ key: AnalysisItem.Source) {
        if pending.first == key {
            generation = UUID()
            active?.cancel()
            active = nil
        }
        pending.removeAll { $0 == key }
        loaders[key] = nil
        items.removeAll { $0.source == key }
        hidden.formIntersection(Set(items.map(\.id)))
        update()
        loadNext()
    }

    func clear() {
        generation = UUID()
        active?.cancel()
        active = nil
        pending = []
        items = []
        hidden = []
        loaders = [:]
        issues = []
        metric = kind.metrics[0]
        resetRange()
    }
}
