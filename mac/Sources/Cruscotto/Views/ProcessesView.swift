import SwiftUI
import Combine

@MainActor
final class ProcessesModel: ObservableObject {
    @Published var rows: [ProcessEntry] = []
    @Published var total = 0
    @Published var categories: [ProcessCategory] = []
    @Published var query = ""
    @Published var category = ""
    @Published var loading = true
    @Published var error: String?
    @Published var lastUpdated: Date?
    @Published var searchText = ""
    @Published var selection: Int?
    @Published var detailTarget: DetailTarget?
    @Published var sortOrder: [KeyPathComparator<ProcessEntry>] = [
        KeyPathComparator(\ProcessEntry.cpuValue, order: .reverse)
    ]

    private var store: Store?
    private var pollTask: Task<Void, Never>?
    private var generation = 0

    func start(store: Store) {
        guard pollTask == nil else { return }
        self.store = store
        Task { await self.load() }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { break }
                await self?.load()
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    func refresh() {
        Task { await load() }
    }

    func setQuery(_ value: String) {
        guard value != query else { return }
        query = value
        Task { await load() }
    }

    func setCategory(_ value: String) {
        guard value != category else { return }
        category = value
        Task { await load() }
    }

    func load() async {
        guard let store else { return }
        generation += 1
        let current = generation
        do {
            let response = try await store.fetchProcesses(
                query: query,
                category: category,
                sort: "cpu",
                order: "desc"
            )
            guard current == generation else { return }
            rows = response.processes
            total = response.total ?? rows.count
            if let fetched = response.categories, !fetched.isEmpty { categories = fetched }
            error = nil
        } catch {
            guard current == generation else { return }
            self.error = error.localizedDescription
        }
        loading = false
        lastUpdated = Date()
    }
}

struct ProcessesView: View {
    let store: Store
    @StateObject private var model = ProcessesModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            stats
            Panel(
                "Process explorer",
                subtitle: "Sorted on the client; footprint measured for the largest processes. List refreshes every 5 s.",
                fillHeight: true
            ) {
                toolbar
                if let error = model.error {
                    ErrorNote(title: "Cannot list processes", message: error)
                }
                table
                HStack {
                    Text("\(model.rows.count) shown")
                        .font(Theme.mono(9.5))
                        .foregroundStyle(Theme.muted2)
                    Spacer()
                    Text("Updated \(Fmt.clock(model.lastUpdated))")
                        .font(Theme.mono(9.5))
                        .foregroundStyle(Theme.muted2)
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 16)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { model.start(store: store) }
        .onDisappear { model.stop() }
        .task(id: model.searchText) {
            let text = model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text != model.query else { return }
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            model.setQuery(text)
        }
        .sheet(item: $model.detailTarget) { target in
            ProcessDetailSheet(store: store, pid: target.pid, name: target.name) {
                model.detailTarget = nil
            }
        }
        .onChange(of: model.selection) { _, newValue in
            guard let pid = newValue,
                  let row = model.rows.first(where: { $0.pid == pid }) else { return }
            model.detailTarget = DetailTarget(pid: pid, name: row.name)
        }
    }

    // MARK: - Stats

    private var stats: some View {
        let rows = model.rows
        let totalCpu = rows.reduce(0) { $0 + ($1.cpuPct ?? 0) }
        let totalMem = rows.reduce(0) { $0 + ($1.bytes ?? 0) }
        let top = rows.max { ($0.cpuPct ?? 0) < ($1.cpuPct ?? 0) }
        let sleeping = rows.filter { ($0.state ?? "").uppercased().hasPrefix("S") }.count
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
            StatCell(label: "Processes", value: String(model.total), sub: Text("\(rows.count) in the current view"))
            StatCell(
                label: "CPU across list",
                value: Fmt.number(totalCpu, digits: 0) + "%",
                sub: Text(top.map { "top: \($0.name) \(Fmt.number($0.cpuPct, digits: 0))%" } ?? "")
            )
            StatCell(label: "Resident memory", value: Fmt.bytes(totalMem), sub: Text("sum of RSS/footprint in the view"))
            StatCell(label: "Sleeping", value: String(sleeping), sub: Text("\(rows.count - sleeping) running or waiting"))
            StatCell(label: "Sampler", value: "\(store.now?.interval ?? 5) s", sub: Text("processes refresh every cycle"))
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.muted2)
                TextField("Filter by name, user or path…", text: $model.searchText)
                    .textFieldStyle(.plain)
                    .font(Theme.sans(11))
                    .foregroundStyle(Theme.text)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.deep)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.border, lineWidth: 1)
            )
            .frame(maxWidth: 320)

            Menu {
                Button("All categories") { model.setCategory("") }
                if !model.categories.isEmpty { Divider() }
                ForEach(model.categories) { item in
                    Button(item.label) { model.setCategory(item.id) }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(model.category.isEmpty
                         ? "All categories"
                         : (model.categories.first { $0.id == model.category }?.label ?? model.category))
                        .font(Theme.sans(10.5))
                        .foregroundStyle(Theme.text2)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .medium))
                        .foregroundStyle(Theme.muted2)
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.border, lineWidth: 1)
                )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()

            Button {
                model.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .help("Refresh now")

            Spacer()

            Chip(text: "\(model.total) processes", tone: .neutral, mono: true)
        }
    }

    // MARK: - Table

    private var table: some View {
        Table(model.rows, selection: $model.selection, sortOrder: $model.sortOrder) {
            TableColumn("Name", value: \.name) { row in
                Text(row.name)
                    .font(Theme.mono(10.5))
                    .foregroundStyle(Theme.text2)
                    .lineLimit(1)
                    .help(row.path ?? row.name)
            }
            .width(min: 140, ideal: 190, max: 300)

            TableColumn("PID", value: \.pid) { row in
                Text(String(row.pid))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.muted)
            }
            .width(52)

            TableColumn("User", value: \.userValue) { row in
                Text(row.userValue.isEmpty ? "—" : row.userValue)
                    .font(Theme.sans(10.5))
                    .foregroundStyle(Theme.muted)
            }
            .width(min: 64, ideal: 80, max: 110)

            TableColumn("Category", value: \.categoryValue) { row in
                CategoryBadge(category: row.category ?? "", label: categoryLabel(row.category))
            }
            .width(100)

            TableColumn("CPU", value: \.cpuValue) { row in
                HStack(spacing: 6) {
                    MiniBar(
                        fraction: (row.cpuPct ?? 0) / 100,
                        color: (row.cpuPct ?? 0) >= 50 ? Theme.warning : Theme.primary,
                        width: 34
                    )
                    Text(Fmt.number(row.cpuPct, digits: 1))
                        .font(Theme.mono(10))
                        .foregroundStyle((row.cpuPct ?? 0) >= 50 ? Theme.warning : Theme.text2)
                        .frame(width: 40, alignment: .trailing)
                }
            }
            .width(92)

            TableColumn("Memory", value: \.memoryValue) { row in
                Text(Fmt.bytes(row.bytes))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.text2)
                    .help(row.measured == "footprint" ? "Physical footprint" : "Resident set size")
            }
            .width(76)


            TableColumn("Uptime", value: \.uptimeValue) { row in
                Text(Fmt.uptime(row.elapsedS))
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.muted)
            }
            .width(66)
        }
        .tableStyle(InsetTableStyle(alternatesRowBackgrounds: false))
        .frame(minHeight: 240, maxHeight: .infinity)
        .background(Theme.surface)
    }

    private func categoryLabel(_ id: String?) -> String {
        guard let id else { return "—" }
        return model.categories.first { $0.id == id }?.label ?? id
    }
}

struct DetailTarget: Identifiable {
    let pid: Int
    let name: String
    var id: Int { pid }
}

private struct CategoryBadge: View {
    let category: String
    let label: String

    private var color: Color {
        switch category {
        case "modello": return Theme.pink
        case "agenti": return Theme.primary
        case "sistema": return Theme.warning
        case "app": return Theme.success
        default: return Theme.muted2
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(label)
                .font(Theme.sans(9.5))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
        }
    }
}
