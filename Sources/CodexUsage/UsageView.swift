import Charts
import SwiftUI

@MainActor
final class PanelState: ObservableObject {
    let rateUpdates = RateUpdates()
    @Published var snapshot = Snapshot()
    @Published var loginEnabled = false
    @Published var loginMessage: String?
    var chooseFolder: () -> Void = {}
    var useDefault: () -> Void = {}
    var retry: () -> Void = {}
    var toggleLogin: () -> Void = {}
}

struct UsageView: View {
    @ObservedObject var state: PanelState
    @State private var today = false
    @State private var rates = false
    @State private var details = false
    private var data: Snapshot { state.snapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                if rates {
                    Button {
                        rates = false
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.plain).accessibilityLabel("Back to usage")
                }
                Text(rates ? "Standard API rates" : "Codex Usage").font(.headline)
                Spacer()
                if !rates { Text("Today · This Mac").foregroundStyle(.secondary) }
                settings
            }
            if rates {
                RateDetails(updates: state.rateUpdates)
            } else {
                switch data.status {
                case .reading:
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Reading sessions…")
                    }
                    .frame(maxWidth: .infinity, minHeight: 100)
                case .inaccessible:
                    Text("Can’t read Codex sessions").font(.title3.bold())
                    Text("Choose the sessions folder and optionally archived_sessions. Access is read-only.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Choose Folder…", action: state.chooseFolder).buttonStyle(.borderedProminent)
                case .ready, .disconnected:
                    dashboard
                }
                if let message = state.loginMessage {
                    Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(18)
        .frame(width: 364)
        .fixedSize(horizontal: false, vertical: true)
        .monospacedDigit()
    }

    private var settings: some View {
        Menu {
            Button("API Rates…") { rates = true }
            Divider()
            Button("Choose Sessions Folder…", action: state.chooseFolder)
            Button("Use Default Location", action: state.useDefault)
            Button("Rescan Sessions", action: state.retry)
            Toggle(
                "Launch at Login", isOn: Binding(get: { state.loginEnabled }, set: { _ in state.toggleLogin() }))
            Divider()
            Button("Quit Codex Usage") { NSApp.terminate(nil) }.keyboardShortcut("q")
        } label: {
            Image(systemName: "gearshape")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Settings")
    }

    @ViewBuilder private var dashboard: some View {
        let usage = data.usage
        if data.status == .disconnected {
            HStack {
                Label("Watcher offline", systemImage: "exclamationmark.triangle")
                Spacer()
                Button("Retry", action: state.retry)
            }.font(.callout)
        }
        HStack(spacing: 16) {
            metric("Total tokens", usage.total.compactTokens)
                .help(usage.total.formatted() + " tokens")
            Divider().frame(height: 40)
            metric(data.coverage == nil ? "API equivalent" : "Priced subtotal", data.estimate)
        }
        if data.partial || data.coverage != nil {
            DisclosureGroup(isExpanded: $details) {
                VStack(alignment: .leading, spacing: 5) {
                    if data.partial {
                        Text(
                            "Some logs are incomplete, exceed safety limits, or start with inherited usage. Only identifiable changes are counted."
                        )
                    }
                    if let coverage = data.coverage {
                        Text(
                            coverage
                                + ". Unknown models and requests without reliable rates are excluded from the estimate."
                        )
                    }
                }.fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            } label: {
                HStack {
                    Text(data.partial ? "Partial session history" : "Partial estimate")
                    Spacer()
                    if data.coverage != nil {
                        let percent = Double(usage.priced) / Double(usage.total)
                        Text(percent.formatted(.percent.precision(.fractionLength(1))) + " priced")
                    }
                }
            }.font(.callout).foregroundStyle(.secondary)
        }
        Divider()
        ActivityChart(buckets: today ? data.hours : data.minutes, today: $today, online: data.status == .ready)
        Divider()
        VStack(alignment: .leading, spacing: 9) {
            Text("Today’s usage").font(.headline).accessibilityAddTraits(.isHeader)
            row("Uncached input", usage.input - usage.cached)
            row("Cached input", usage.cached)
            row("Output", usage.output)
            row("Sessions", data.sessions)
        }
        Divider()
        HStack {
            Button("Standard API rates") { rates = true }.buttonStyle(.link)
            Spacer()
            if let date = usage.last {
                Text("Last activity \(date.formatted(date: .omitted, time: .shortened))")
            } else {
                Text("No activity today")
            }
        }.font(.callout).foregroundStyle(.secondary)
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).foregroundStyle(.secondary)
            Text(value).font(.system(size: 26, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.65)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ label: String, _ count: Int) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(count.formatted()).fontWeight(.medium)
        }
    }
}

private struct ActivityChart: View {
    let buckets: [Bucket]
    @Binding var today: Bool
    let online: Bool
    @State private var hovered: Int?
    private var selection: Bucket? {
        guard let hovered, buckets.indices.contains(hovered) else { return nil }
        return buckets[hovered]
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                if let selected = selection {
                    Text("\(clock(selected.id)) · \(selected.count.formatted())")
                        .font(.callout).lineLimit(1).minimumScaleFactor(0.8)
                } else {
                    Circle().fill(online ? Color.green : .orange).frame(width: 7, height: 7)
                    Text(today ? "Tokens / hour" : "Tokens / min").fontWeight(.medium)
                }
                Spacer()
                Picker("Range", selection: $today) {
                    Text("1 hour").tag(false)
                    Text("Today").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 132)
            }
            Chart(buckets.indices, id: \.self) { i in
                BarMark(x: .value("Time", String(i)), y: .value("Tokens", buckets[i].count), width: .ratio(0.76))
                    .foregroundStyle(Color.blue.opacity(selection == nil || hovered == i ? 1 : 0.45))
                    .cornerRadius(2)
                    .accessibilityLabel(clock(buckets[i].id))
                    .accessibilityValue("\(buckets[i].count.formatted()) tokens")
            }
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine()
                    AxisValueLabel { if let count = value.as(Int.self) { Text(count.compactTokens) } }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            if case .active(let point) = phase {
                                let rect = geo[proxy.plotAreaFrame]
                                let x = point.x - rect.minX
                                hovered =
                                    rect.contains(point)
                                    ? Int(x / max(1, rect.width) * Double(buckets.count)) : nil
                            } else {
                                hovered = nil
                            }
                        }
                }
            }
            .frame(height: 92)
            HStack {
                if let first = buckets.first { Text(clock(first.id)) }
                Spacer()
                if buckets.count > 3 {
                    Text(clock(buckets[buckets.count / 2].id))
                    Spacer()
                }
                Text("Now")
            }.font(.caption).foregroundStyle(.secondary).padding(.trailing, 22)
        }
    }

    private func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }
}

struct RateDetails: View {
    @ObservedObject var updates: RateUpdates

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("USD per million text tokens").foregroundStyle(.secondary)
            Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("Model").gridColumnAlignment(.leading)
                    Text("Input")
                    Text("Cached")
                    Text("Output")
                }.fontWeight(.medium)
                ForEach(updates.models.keys.sorted(), id: \.self) { name in
                    if let rate = updates.models[name] {
                        GridRow {
                            Text(name)
                            Text(rate.input.formatted())
                            Text(rate.cached.formatted())
                            Text(rate.output.formatted())
                        }
                    }
                }
            }.font(.callout)
            Divider()
            Toggle("Update daily from OpenAI", isOn: Binding(get: { updates.enabled }, set: updates.setEnabled))
            HStack {
                if let checked = updates.table?.checked {
                    Text("Checked \(checked.formatted(date: .abbreviated, time: .shortened))")
                } else {
                    Text("Bundled rates · Dec 25, 2026")
                }
                Spacer()
                if updates.enabled {
                    Button(updates.checking ? "Checking…" : "Check Now") { updates.schedule(force: true) }
                        .disabled(updates.checking)
                }
            }.font(.callout)
            if updates.enabled && updates.failed && !updates.checking {
                Text("Couldn’t update. Keeping the rates shown above.").foregroundStyle(.secondary)
            }
            Text("Only the public pricing page is requested. Session data stays on this Mac.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Text(
                "Above 272k input tokens per request, applicable models use 2× input and cached rates and 1.5× output rates."
            )
            Text(
                "Estimates exclude unrecognized models, ambiguous requests, cache writes and tools. Your plan, credits and speed can change what you pay."
            )
            .foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true)
    }
}
