import SwiftUI
import AlasCore

struct LogTerminalView: View {
    @Environment(AppModel.self) private var model
    @State private var filter: LogLevelFilter = .all
    @State private var searchQuery = ""
    @State private var paused = false
    @State private var stickToBottom = true
    @State private var activeMatchIndex = 0
    @State private var matchCount = 0
    @State private var stats = LogTerminalStats()
    @State private var clearToken = 0
    @FocusState private var searchFocused: Bool

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            toolbar
            Divider()
            LogTextView(
                store: model.logStore,
                filter: filter,
                paused: paused,
                stickToBottom: stickToBottom,
                searchQuery: searchQuery,
                activeMatchIndex: activeMatchIndex,
                clearToken: clearToken,
                matchCount: $matchCount,
                stats: $stats,
                onRevealErrorDir: { errorDir in
                    model.revealErrorDir(errorDir)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            statusBar
        }
        .sheet(item: $model.errorScreenshotPreview) { preview in
            ErrorScreenshotSheet(preview: preview)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onChange(of: searchQuery) { _, _ in
            activeMatchIndex = 0
        }
        .onChange(of: matchCount) { _, newValue in
            if activeMatchIndex >= newValue {
                activeMatchIndex = 0
            }
        }
        .onChange(of: model.logClearRequestToken) { _, _ in
            clearToken += 1
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            Picker("Level", selection: $filter) {
                Text("ALL").tag(LogLevelFilter.all)
                Text(verbatim: "INFO").tag(LogLevelFilter.info)
                Text(verbatim: "WARNING").tag(LogLevelFilter.warning)
                Text(verbatim: "ERROR").tag(LogLevelFilter.error)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 250)
            .help("Filter by minimum log level")

            searchField

            Spacer(minLength: 8)

            pauseButton
            followButton

            Button {
                model.logStore.clear()
                clearToken += 1
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.glass)
            .help("Clear the log view buffer")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    @ViewBuilder
    private var pauseButton: some View {
        if paused {
            Button {
                paused.toggle()
            } label: {
                Label("Resume", systemImage: "play.fill")
            }
            .buttonStyle(.glassProminent)
            .tint(.orange)
            .help("Resume live log output")
        } else {
            Button {
                paused.toggle()
            } label: {
                Label("Pause", systemImage: "pause.fill")
            }
            .buttonStyle(.glass)
            .help("Pause the view (ring buffer keeps collecting)")
        }
    }

    @ViewBuilder
    private var followButton: some View {
        if stickToBottom {
            Button {
                stickToBottom.toggle()
            } label: {
                Label("Follow", systemImage: "arrow.down.to.line.compact")
            }
            .buttonStyle(.glassProminent)
            .help("Auto-scroll to the newest line (on)")
        } else {
            Button {
                stickToBottom.toggle()
            } label: {
                Label("Follow", systemImage: "arrow.down.to.line")
            }
            .buttonStyle(.glass)
            .help("Auto-scroll to the newest line (off)")
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search logs (⌘F)", text: $searchQuery)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .frame(minWidth: 150, idealWidth: 210, maxWidth: 280)
            if !searchQuery.isEmpty {
                Text(verbatim: matchCount == 0 ? "0/0" : "\(min(activeMatchIndex + 1, matchCount))/\(matchCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(matchCount == 0 ? .red : .secondary)
                    .fixedSize()
                Button {
                    guard matchCount > 0 else { return }
                    activeMatchIndex = (activeMatchIndex - 1 + matchCount) % matchCount
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.borderless)
                .disabled(matchCount == 0)
                .help("Previous match")

                Button {
                    guard matchCount > 0 else { return }
                    activeMatchIndex = (activeMatchIndex + 1) % matchCount
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.borderless)
                .disabled(matchCount == 0)
                .help("Next match")

                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Clear search")
            }
            Button("") {
                searchFocused = true
            }
            .keyboardShortcut("f", modifiers: .command)
            .buttonStyle(.plain)
            .frame(width: 0, height: 0)
            .opacity(0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(searchFocused ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.08))
        )
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            Text("\(stats.displayed) shown · \(stats.ring) buffered · cap 10,000")
                .monospacedDigit()
            if stats.dropped > 0 {
                Text("· \(stats.dropped) evicted")
                    .monospacedDigit()
                    .foregroundStyle(.orange)
            }
            if paused {
                Label("Paused — view frozen, ring keeps buffering", systemImage: "pause.circle.fill")
                    .foregroundStyle(.orange)
            }
            Spacer()
            Text("Click a log/error/<ts> path to preview screenshots")
                .foregroundStyle(.tertiary)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.bar)
    }
}
