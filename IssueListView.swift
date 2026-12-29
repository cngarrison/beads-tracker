// IssueListView.swift
// IssueListView, IssueRow, IssueDetailSheet, IssueEditSheet.

import SwiftUI
import AppKit
import WebKit

// MARK: - Date Parsing Helper

fileprivate func dueColor(from isoString: String) -> Color {
    guard let date = parseISO8601Date(isoString) else { return .primary }
    let interval = date.timeIntervalSinceNow
    if interval < 0 { return .red }           // overdue
    if interval < 172_800 { return .orange }  // <48h
    return .primary
}

fileprivate func parseISO8601Date(_ isoString: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var date = formatter.date(from: isoString)
    if date == nil {
        formatter.formatOptions = [.withInternetDateTime]
        date = formatter.date(from: isoString)
    }
    return date
}

// MARK: - Search Scope

/// All scopes are matched locally against WorkspaceStore data (case-insensitive substring).
/// The store reads comments only while a window's scope is `.comments`.
enum SearchScope: String, CaseIterable {
    case title       = "Title"
    case description = "Description"
    case notes       = "Notes"
    case all         = "All Content"   // Title, Description or Notes
    case comments    = "Comments"
    case id          = "ID"
}

/// Order of the Issues list. Children are ordered the same way under their parent.
enum IssueSort: String, CaseIterable {
    case priority = "Priority"        // bd list's order: priority, then newest created
    case updated  = "Last Modified"   // most recent change in the issue or a visible descendant
    case created  = "Created"         // newest first
    case status   = "Status"          // In Progress, Open, Blocked, Deferred, Closed; then priority order
}

/// What the Issues list is divided into sections by.
enum IssueGrouping: String, CaseIterable {
    case none     = "None"
    case type     = "Type"
    case status   = "Status"
    case assignee = "Assignee"
    case label    = "Label"
}

/// One section of the grouped Issues list.
struct IssueGroup: Identifiable {
    /// Not a plain String: List would take one for an issue ID and let the header be selected.
    struct ID: Hashable {
        let grouping: IssueGrouping
        let value: String   // empty for the issues without one
    }
    let id: ID
    let title: String
    let issues: [BeadsIssue]   // top-level rows, in the list's order

    /// The rows that match the filters, children included, as the count above the list has them.
    var countText: String {
        issueCountText(total: matching, topLevel: issues.filter { !$0.isContext }.count)
    }
    var matching: Int {
        func count(_ list: [BeadsIssue]) -> Int {
            list.reduce(0) { $0 + ($1.isContext ? 0 : 1) + count($1.children ?? []) }
        }
        return count(issues)
    }
}

/// The order statuses are listed in, by the Status sort and grouping.
private let statusOrder = ["in_progress", "open", "blocked", "deferred", "closed"]

private func statusDisplayName(_ status: String) -> String {
    switch status {
    case "open": return "Open"
    case "in_progress": return "In Progress"
    case "blocked": return "Blocked"
    case "deferred": return "Deferred"
    case "closed": return "Closed"
    default: return status
    }
}

/// Divides the top-level rows of `tree` into sections, keeping their order. Children stay under
/// their parent, whose own value picks the section. An issue is listed under each of its labels.
/// Types are in the order of `types` and statuses in `statusOrder`, with any others after them;
/// assignees and labels are alphabetical. Issues without a value come last.
func groupedIssues(_ tree: [BeadsIssue], by grouping: IssueGrouping, types: [String]) -> [IssueGroup] {
    func keys(_ issue: BeadsIssue) -> Set<String> {
        switch grouping {
        case .none:     return []
        case .type:     return [issue.issueType ?? ""]
        case .status:   return [issue.status]
        case .assignee: return [issue.assignee ?? ""]
        case .label:
            let labels = Set(issue.labels ?? [])
            return labels.isEmpty ? [""] : labels
        }
    }
    func title(_ key: String) -> String {
        if key.isEmpty { return "No \(grouping.rawValue.lowercased())" }
        switch grouping {
        case .type:   return key.capitalized
        case .status: return statusDisplayName(key)
        default:      return key
        }
    }
    var sections: [String: [BeadsIssue]] = [:]
    for issue in tree {
        for key in keys(issue) { sections[key, default: []].append(issue) }
    }
    let order = grouping == .type ? types : grouping == .status ? statusOrder : []
    func rank(_ key: String) -> Int { key.isEmpty ? .max : order.firstIndex(of: key) ?? order.count }
    return sections.keys.sorted { a, b in
        let ra = rank(a), rb = rank(b)
        if ra != rb { return ra < rb }
        let byName = a.localizedStandardCompare(b)
        return byName != .orderedSame ? byName == .orderedAscending : a < b
    }.map { IssueGroup(id: .init(grouping: grouping, value: $0), title: title($0), issues: sections[$0] ?? []) }
}

/// Comments fetched for one issue, and the issue's `updated_at` at the time.
private struct FetchedComments {
    let updatedAt: String
    let comments: [BeadsComment]
}

// MARK: - Issue List View

/// "281 issues · 234 top-level", or just "281 issues" when nothing is nested.
func issueCountText(total: Int, topLevel: Int) -> String {
    let all = "\(total) issue\(total == 1 ? "" : "s")"
    return total == topLevel ? all : "\(all) \u{00B7} \(topLevel) top-level"
}

/// The issues of `all` that match, plus the parents above them that don't, marked `isContext`,
/// so that a match stays nested where it belongs instead of moving to the top level. Keeps the
/// order of `all`.
func addingContextParents(_ all: [BeadsIssue], matching: (BeadsIssue) -> Bool) -> [BeadsIssue] {
    let matched = Set(all.filter(matching).map(\.id))
    let parents = Dictionary(all.compactMap { i in i.parentID.map { (i.id, $0) } }, uniquingKeysWith: { _, last in last })
    var context = Set<String>()
    for id in matched {
        var next = parents[id]
        // Stops at a parent already added, which also guards against a parent cycle.
        while let parent = next, matched.contains(parent) || context.insert(parent).inserted {
            if matched.contains(parent) { break }   // its own parents are added on its turn
            next = parents[parent]
        }
    }
    return all.compactMap { issue in
        if matched.contains(issue.id) { return issue }
        guard context.contains(issue.id) else { return nil }
        var parent = issue
        parent.isContext = true
        return parent
    }
}

/// Whether an issue's ID contains any of the IDs typed, separated by spaces and/or commas.
func idMatches(_ id: String, query: String) -> Bool {
    let terms = query.split(whereSeparator: { $0 == "," || $0.isWhitespace })
    return terms.isEmpty || terms.contains { id.localizedCaseInsensitiveContains($0) }
}

struct IssueListView: View {
    let workingDirectory: String
    var refreshTrigger: Int = 0
    @Binding var detailPanelWidth: Double

    /// Displayed tree: the workspace store's issues after local filters and nesting.
    @State private var issues:       [BeadsIssue] = []
    /// `issues` in sections; empty when the list isn't grouped.
    @State private var issueGroups:  [IssueGroup] = []
    /// The displayed issues that match the filters, children included, and those of them that have
    /// no parent row. The dimmed parents (`isContext`) count in neither.
    @State private var totalIssueCount = 0
    @State private var topLevelIssueCount = 0
    /// Action failures (claim/close/status); load failures come from the store.
    @State private var errorMessage: String? = nil
    @State private var copiedID:     String? = nil
    @State private var detailIssue:  BeadsIssue? = nil
    @State private var editIssue:    BeadsIssue? = nil

    // Shared in-memory copy of this window's workspace, kept live from `bd events tail`
    // (see WorkspaceStore / BeadsEventsWatcher)
    @StateObject private var workspace = WorkspaceStoreHandle()
    private var store: WorkspaceStore? { workspace.store }
    /// The directory to run `bd` in for this window's issues. Prefer it to `workingDirectory`
    /// in actions: row closures (kept by an unchanged IssueRowSlot) and onChange closures run
    /// on an older struct copy whose `workingDirectory` may be a previous workspace (GUIDELINES
    /// #5), while the store handle is shared, current state.
    private var activeDirectory: String { store?.path ?? workingDirectory }

    // Persistent state (SceneStorage for per-window persistence across quit/reopen)
    @SceneStorage("expandedIDsJSON") private var expandedIDsJSON: String = "[]"
    @SceneStorage("selectedIDsJSON") private var selectedIDsJSON: String = "[]"
    /// Dimmed parents (`isContext`) start expanded, so the matches under them show; these are the
    /// ones collapsed by hand.
    @SceneStorage("collapsedContextIDsJSON") private var collapsedContextIDsJSON: String = "[]"
    
    // Selection state: @State intermediary synced with @SceneStorage
    // (needed because List selection binding requires the state to be applied AFTER rows render)
    @State private var selectedIDs: Set<String> = []
    // Filters and search are kept per window across launches (SceneStorage), so e.g. an ID
    // search for the issues being worked on survives a restart. Sets are stored as JSON.
    @SceneStorage("filterStatusesJSON")   private var selectedStatusesJSON: String = "[\"open\"]"
    @SceneStorage("filterPrioritiesJSON") private var selectedPrioritiesJSON: String = "[\"0\",\"1\",\"2\",\"3\",\"4\"]"
    /// Types hidden by the Type menu (not the ones shown, so a type that appears later shows).
    @SceneStorage("filterExcludedTypesJSON") private var excludedTypesJSON: String = "[]"
    @SceneStorage("filterLabelsJSON")     private var selectedLabelsJSON: String = "[]"
    @SceneStorage("titleSearch")          private var titleSearch: String = ""
    private var selectedStatuses: Set<String> { decodeIDSet(selectedStatusesJSON) }
    private var selectedPriorities: Set<String> { decodeIDSet(selectedPrioritiesJSON) }
    private var excludedTypes: Set<String> { decodeIDSet(excludedTypesJSON) }
    private var selectedLabels: Set<String> { decodeIDSet(selectedLabelsJSON) }
    /// Labels and types present in the workspace (and the types `bd types` lists), for the menus.
    @State private var knownLabels: [String] = []
    @State private var knownTypes: [String] = []
    @State private var bdTypes: [String] = []
    @SceneStorage("searchScope") private var searchScope: SearchScope = .title
    @SceneStorage("issueSort") private var issueSort: IssueSort = .priority
    @SceneStorage("issueGrouping") private var issueGrouping: IssueGrouping = .none
    @FocusState private var searchFocused: Bool
    // Detail panel review bar: find-in-details term and "Needs you" mode
    @State private var panelFind: String = ""
    @StateObject private var findNavigator = FindNavigator()
    // "Needs you" is on for the issues it was turned on for (this window, until relaunch),
    // or for every issue when Always is chosen (kept across relaunch).
    @SceneStorage("needsYouAlways") private var needsYouAlways = false
    @State private var needsYouIDs: Set<String> = []
    @State private var showReviewSettings = false
    @State private var showRefreshError = false
    /// Bumped when the user changes the search, scope, sort, grouping or a filter, to scroll the list to the top.
    @State private var scrollToTopTick = 0
    @FocusState private var panelFindFocused: Bool
    @State private var reviewBarWidth: CGFloat = 400   // measured; decides where the match controls go
    
    // Expanded state: computed property works fine with DisclosureGroup
    private var expandedIDs: Set<String> {
        get { decodeIDSet(expandedIDsJSON) }
        nonmutating set { expandedIDsJSON = encodeIDSet(newValue) }
    }

    private var collapsedContextIDs: Set<String> {
        get { decodeIDSet(collapsedContextIDsJSON) }
        nonmutating set { collapsedContextIDsJSON = encodeIDSet(newValue) }
    }

    /// Searching by ID shows matches whatever their status, priority or type: if you know the
    /// ID, you want to see it. Other scopes keep the filters.
    private var isIDSearchIgnoringFilters: Bool {
        searchScope == .id && !titleSearch.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var isSearchingComments: Bool {
        searchScope == .comments && !titleSearch.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// The menu filters, decoded once per filtering pass rather than once per issue.
    private struct FilterSets {
        let statuses: Set<String>
        let priorities: Set<String>
        let excludedTypes: Set<String>
        let labels: Set<String>
        let ignoring: Bool
        let comments: [String: [String: String]]   // comment texts by issue id then comment id
    }

    private func currentFilterSets(comments: [String: [String: String]]?) -> FilterSets {
        FilterSets(statuses: selectedStatuses, priorities: selectedPriorities,
                   excludedTypes: excludedTypes, labels: selectedLabels,
                   ignoring: isIDSearchIgnoringFilters, comments: comments ?? [:])
    }

    private func passesLocalFilters(_ issue: BeadsIssue, _ f: FilterSets) -> Bool {
        // Mirrors `bd list --all` when every status (or none) is selected: unlisted
        // statuses show too.
        let allStatuses: Set<String> = ["open", "in_progress", "blocked", "deferred", "closed"]
        if !f.ignoring, !f.statuses.isEmpty, f.statuses != allStatuses,
           !f.statuses.contains(issue.status) { return false }

        let allPriorities: Set<String> = ["0", "1", "2", "3", "4"]
        if !f.ignoring, !f.priorities.isEmpty, f.priorities != allPriorities,
           !f.priorities.contains(String(issue.priority)) { return false }

        // Hide only the types the menu has unticked; an issue with no type always shows.
        if !f.ignoring, !f.excludedTypes.isEmpty,
           let type = issue.issueType, f.excludedTypes.contains(type) { return false }

        // Any of the ticked labels (OR).
        if !f.ignoring, !f.labels.isEmpty,
           !(issue.labels ?? []).contains(where: { f.labels.contains($0) }) { return false }

        let q = titleSearch.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        switch searchScope {
        case .title:       return issue.title.localizedCaseInsensitiveContains(q)
        case .description: return issue.description?.localizedCaseInsensitiveContains(q) ?? false
        case .notes:       return issue.notes?.localizedCaseInsensitiveContains(q) ?? false
        case .all:         return issue.title.localizedCaseInsensitiveContains(q)
                               || issue.description?.localizedCaseInsensitiveContains(q) == true
                               || issue.notes?.localizedCaseInsensitiveContains(q) == true
        case .comments:    return f.comments[issue.id]?.values.contains { $0.localizedCaseInsensitiveContains(q) } ?? false
        case .id:          return idMatches(issue.id, query: q)
        }
    }

    /// The store's list is already in `.priority` order. bd's timestamps are fixed-width UTC
    /// (`2026-10-28T04:38:16Z`), so comparing the strings compares the times.
    private func sortedForDisplay(_ flat: [BeadsIssue]) -> [BeadsIssue] {
        func newestFirst(_ key: (BeadsIssue) -> String) -> [BeadsIssue] {
            flat.sorted { a, b in
                let ka = key(a), kb = key(b)
                return ka != kb ? ka > kb : a.id < b.id
            }
        }
        switch issueSort {
        case .priority: return flat
        case .updated:
            let latest = latestVisibleChange(flat)
            return newestFirst { latest[$0.id] ?? $0.updatedAt }
        case .created:  return newestFirst { $0.createdAt ?? "" }
        case .status:
            func rank(_ s: String) -> Int { statusOrder.firstIndex(of: s) ?? statusOrder.count }
            // `flat` is in priority order; the index keeps that order within a status.
            return flat.enumerated().sorted { a, b in
                let ra = rank(a.element.status), rb = rank(b.element.status)
                return ra != rb ? ra < rb : a.offset < b.offset
            }.map(\.element)
        }
    }

    /// For Last Modified: each issue's newest `updatedAt` among itself and its descendants in
    /// `flat` (the displayed list), so an epic rises when a visible child changes. Hidden
    /// children don't count, so the order always matches what's on screen.
    private func latestVisibleChange(_ flat: [BeadsIssue]) -> [String: String] {
        var children: [String: [BeadsIssue]] = [:]
        for issue in flat { if let p = issue.parentID { children[p, default: []].append(issue) } }
        var latest: [String: String] = [:]
        func visit(_ issue: BeadsIssue) -> String {
            if let known = latest[issue.id] { return known }
            latest[issue.id] = issue.updatedAt   // guards against a parent cycle
            let newest = (children[issue.id] ?? []).map(visit).reduce(issue.updatedAt, max)
            latest[issue.id] = newest
            return newest
        }
        flat.forEach { _ = visit($0) }
        return latest
    }

    // Copy details toolbar feedback
    @State private var isCopyingDetails = false
    @State private var showCopied = false

    // Detail panel
    @State private var showDetailPanel = true
    @State private var isChangingStatus = false
    @State private var showStatusChanged = false
    @State private var panelContents: [BeadsIssueDetail] = []
    @State private var panelLoading = false
    @State private var panelLoadingProgress: Int = 0
    @State private var panelError: String? = nil
    @State private var detailLoadTask: Task<Void, Never>? = nil
    /// Comments per issue from `bd show` (`bd list` has none), with the `updated_at` they were
    /// fetched at; refetched when the store's copy of the issue moves on (a comment updates it).
    @State private var panelComments: [String: FetchedComments] = [:]
    /// Comment fetches run only for cards on screen (LazyVStack onAppear/onDisappear), at most
    /// `maxCommentFetches` `bd show` at a time; selecting dozens of issues would otherwise start
    /// dozens of `bd` processes and rebuild the panel once per result.
    @State private var visibleCardIDs: Set<String> = []
    @State private var commentQueue: [String] = []
    @State private var commentFetches: Set<String> = []
    @State private var panelRefreshPending = false
    private static let maxCommentFetches = 4
    /// The `bd show` fallback used before the store loads; cancelled once the store can serve.
    @State private var panelFallbackTask: Task<Void, Never>? = nil
    @FocusState private var listFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                listToolbar
                Divider()
                filterBar
                Divider()
                listContent
            }
            .frame(minWidth: 200)

            if showDetailPanel {
                // Drag handle
                ZStack {
                    Rectangle()
                        .fill(Color(nsColor: .separatorColor))
                        .frame(width: 1)
                    Rectangle()
                        .fill(Color.clear)
                        .frame(width: 16)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 1)
                                .onChanged { value in
                                    let newWidth = detailPanelWidth - value.translation.width
                                    detailPanelWidth = max(280, min(1100, newWidth))
                                }
                        )
                        .onHover { inside in
                            if inside { NSCursor.resizeLeftRight.push() }
                            else { NSCursor.pop() }
                        }
                }
                .frame(width: 16)

                detailPanel
                    .frame(width: CGFloat(detailPanelWidth))
            }
        }
        .task {
            workspace.setUsesComments(searchScope == .comments)
            workspace.attach(workingDirectory)
        }
        // NOTE: intentionally no `.onDisappear { workspace.detach() }` here — SwiftUI can
        // fire onDisappear on a transient view teardown/recreate during initial layout,
        // which would stop the store's watcher before it ever starts (diagnosed root cause
        // of the app always launching in "Manual" mode). Instead the store is released when
        // this view's NSWindow actually closes (SwiftUI may keep the @StateObject alive for
        // scene restoration, so deinit alone isn't reliable — bt-elk); the store stops its
        // `bd events tail` once no window uses it, and AppDelegate.applicationWillTerminate
        // covers app quit.
        .background(WindowCloseObserver { [workspace] in workspace.detach() })
        .overlay(alignment: .top) {
            if let msg = store?.watcher.toastMessage {
                Text(msg)
                    .font(.caption)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.thickMaterial, in: Capsule())
                    .shadow(radius: 2)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store?.watcher.toastMessage)
        // The store's issues changed (event, re-read, or a different store attached). The
        // published value arrives before `workspace.issues` updates, so pass it through.
        .onReceive(workspace.$issues) { flat in
            applyLocalFilters(flat)
            refreshPanel()   // the panel follows live changes to the selected issues
        }
        .onReceive(workspace.$comments) { comments in
            if isSearchingComments, let comments { applyLocalFilters(comments: comments) }
        }
        .onChange(of: workingDirectory) { newDir in workspace.attach(newDir) }
        .onChange(of: refreshTrigger) { _ in refreshAfterOwnChange() }
        .task(id: workingDirectory) {
            let dir = workingDirectory
            bdTypes = await Task.detached { BeadsRunner.availableTypes(workingDirectory: dir) }.value
            updateKnownTypes()
        }
        .onChange(of: selectedStatuses)   { _ in applyLocalFilters(); scrollToTopTick += 1 }
        .onChange(of: searchScope)        { scope in
            workspace.setUsesComments(scope == .comments)
            applyLocalFilters()
            scrollToTopTick += 1
        }
        .onChange(of: selectedPriorities) { _ in applyLocalFilters(); scrollToTopTick += 1 }
        .onChange(of: excludedTypes)      { _ in applyLocalFilters(); scrollToTopTick += 1 }
        .onChange(of: selectedLabels)     { _ in applyLocalFilters(); scrollToTopTick += 1 }
        .onChange(of: titleSearch)        { _ in applyLocalFilters(); scrollToTopTick += 1 }
        .onChange(of: issueSort)          { _ in applyLocalFilters(); scrollToTopTick += 1 }
        .onChange(of: issueGrouping)      { _ in applyLocalFilters(); scrollToTopTick += 1 }
        .onChange(of: selectedIDs) { newSelection in
            // Persist selection to SceneStorage
            selectedIDsJSON = encodeIDSet(newSelection)
            
            // Debounced detail panel update
            detailLoadTask?.cancel()
            detailLoadTask = Task {
                try? await Task.sleep(nanoseconds: 200_000_000) // 200ms debounce
                guard !Task.isCancelled else { return }
                refreshPanel()
            }
        }
        .sheet(item: $detailIssue) { issue in
            IssueDetailSheet(issue: issue, workingDirectory: workingDirectory)
        }
        .sheet(item: $editIssue) { issue in
            let w = NSApp.mainWindow?.frame.size.width ?? NSApp.keyWindow?.frame.size.width ?? 920
            let h = NSApp.mainWindow?.frame.size.height ?? NSApp.keyWindow?.frame.size.height ?? 800
            IssueEditSheet(
                issue: issue,
                workingDirectory: workingDirectory,
                preferredWidth: w,
                preferredHeight: h,
                onSaved: { refreshAfterOwnChange() }
            )
        }
    }

    // MARK: - Toolbar

    private var listToolbar: some View {
        HStack {
            if !issues.isEmpty {
                Text(issueCountLabel)
                    .foregroundStyle(.secondary).font(.subheadline)
                    .lineLimit(1)
                    .help("\(issueCountLabel)\nMatching the filters, including children under collapsed rows. Dimmed parents don\u{2019}t match and aren\u{2019}t counted.")
            }

            liveStatusIndicator

            Spacer()

            // Copy feedback
            if isCopyingDetails {
                ProgressView().scaleEffect(0.7).padding(.trailing, 2)
            } else if showCopied {
                Text("Copied!").font(.caption).foregroundStyle(.green)
            }

            Button {
                Task { await copyDetailsAsMarkdown(ids: Array(selectedIDs)) }
            } label: {
                Label(selectedIDs.count == 1 ? "Copy Issue" : "Copy Issues", systemImage: "doc.on.clipboard")
            }
            .buttonStyle(.bordered).controlSize(.small)
            .disabled(selectedIDs.isEmpty || isCopyingDetails)
            .help("Copy details of selected issues as Markdown")

            Button {
                withAnimation { showDetailPanel.toggle() }
            } label: {
                Label(showDetailPanel ? "Hide Details" : "Show Details", systemImage: "sidebar.right")
            }
            .buttonStyle(.bordered).controlSize(.small)
            .help(showDetailPanel ? "Hide detail panel" : "Show detail panel")

            // Background re-read indicator (the list itself stays on screen once loaded)
            if let store, store.hasLoaded {
                if store.isLoading {
                    ProgressView().scaleEffect(0.5).frame(width: 16, height: 16)
                        .help("Refreshing\u{2026}")
                } else if let error = store.errorMessage ?? store.commentsError {
                    Button {
                        showRefreshError.toggle()
                    } label: {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Last refresh failed")
                    .help("Last refresh failed; showing earlier data. Click for the message.\n\(error)")
                    .popover(isPresented: $showRefreshError, arrowEdge: .bottom) {
                        refreshErrorDetails(error)
                    }
                }
            }

            Button { store?.rebaseline() } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered).controlSize(.small)
            .keyboardShortcut("r", modifiers: .command)
            .help("Re-read all issues (\u{2318}R)")
            .disabled(store == nil || store?.isLoading == true)
        }
        .padding(.horizontal).padding(.vertical, 8)
        .background(.bar)
    }

    private var issueCountLabel: String { issueCountText(total: totalIssueCount, topLevel: topLevelIssueCount) }

    // MARK: - Live/Manual Status Indicator

    private var isLive: Bool { store?.watcher.isLive ?? false }

    private var liveStatusIndicator: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(isLive ? Color.green : Color.gray)
                .frame(width: 8, height: 8)
            Text(isLive ? "Live" : "Manual")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 10)
        .help(isLive
              ? "Live updates active — the list refreshes automatically as changes occur"
              : "Manual refresh only — live updates are unavailable for this workspace")
    }

    // MARK: - List Content

    @ViewBuilder
    private var listContent: some View {
        if workingDirectory.isEmpty {
            emptyState(icon: "folder.badge.questionmark",
                       title: "No Repository Selected",
                       message: "Use the Choose\u{2026} button to select a beads repository.")
        } else if let error = errorMessage ?? (store?.hasLoaded == false ? store?.errorMessage : nil) {
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 36)).foregroundStyle(.orange)
                Text(error).multilineTextAlignment(.center).foregroundStyle(.secondary).textSelection(.enabled)
                Button("Retry") { errorMessage = nil; store?.rebaseline() }.buttonStyle(.bordered)
            }
            .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store?.hasLoaded != true {
            // First load only; later re-reads keep the list on screen.
            let count = store?.loadingCount ?? 0
            VStack(spacing: 12) {
                ProgressView()
                Text(count > 0 ? "Loading issues\u{2026} (\(count) found)" : "Loading issues\u{2026}")
                    .foregroundStyle(.secondary).font(.subheadline)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isSearchingComments, workspace.comments == nil {
            commentsPending
        } else if issues.isEmpty {
            emptyState(icon: "tray",
                       title: "No Issues",
                       message: "This repository has no open issues.")
        } else {
            ScrollViewReader { proxy in
                List(selection: $selectedIDs) {
                    if issueGroups.isEmpty {
                        ForEach(issues) { issue in
                            issueTreeNode(issue)
                        }
                    } else {
                        // Grouped by label, an issue can have a row in several sections. They share
                        // its selection and expansion.
                        ForEach(issueGroups) { group in
                            Section {
                                ForEach(group.issues) { issue in
                                    issueTreeNode(issue)
                                }
                            } header: {
                                groupHeader(group)
                            }
                        }
                    }
                }
                .listStyle(.plain)
                // Double-click (or Return) on a single selected row edits it; rows keep their own
                // context menus.
                .contextMenu(forSelectionType: String.self, menu: { _ in }, primaryAction: { ids in
                    if ids.count == 1, let id = ids.first { openEditor(for: id) }
                })
                .focused($listFocused)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // A search/filter/sort/grouping change can add rows above the viewport; show the results
                // from the top. Live store updates don't bump the tick, so they keep position.
                .onChange(of: scrollToTopTick) { _ in
                    // By the first section when grouped: its first row would hide the header.
                    if let first = issueGroups.first?.id {
                        proxy.scrollTo(first, anchor: .top)
                    } else if let first = issues.first?.id {
                        proxy.scrollTo(first, anchor: .top)
                    }
                }
            }
        }
    }

    private func groupHeader(_ group: IssueGroup) -> some View {
        HStack(spacing: 6) {
            Text(group.title).font(.subheadline).fontWeight(.semibold)
            Text("\(group.matching)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .help(group.countText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.title), \(group.countText)")
    }

    /// Shown in place of the list while the first read of the comments runs, or if it failed.
    @ViewBuilder
    private var commentsPending: some View {
        VStack(spacing: 12) {
            if let error = store?.commentsError {
                Text(error).multilineTextAlignment(.center).foregroundStyle(.secondary).textSelection(.enabled)
                Button("Retry") { store?.readComments() }.buttonStyle(.bordered)
            } else {
                ProgressView()
                Text("Loading comments\u{2026}").foregroundStyle(.secondary).font(.subheadline)
            }
        }
        .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Detail Panel

    private var detailPanel: some View {
        VStack(spacing: 0) {
            // Panel header bar
            HStack {
                Text("Detail")
                    .font(.subheadline).fontWeight(.semibold)
                if selectedIDs.count > 1 {
                    Text("\(selectedIDs.count)")
                        .font(.caption2).fontWeight(.semibold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.accentColor, in: Capsule())
                }
                Spacer()

                if !commentFetches.isEmpty || !commentQueue.isEmpty {
                    ProgressView().scaleEffect(0.5).frame(width: 16, height: 16)
                        .help("Loading comments\u{2026}")
                }

                // Status change feedback
                if isChangingStatus {
                    ProgressView().scaleEffect(0.7).padding(.trailing, 2)
                } else if showStatusChanged {
                    Text("✓").font(.caption).foregroundStyle(.green)
                }

                // Edit button (single selection only)
                if selectedIDs.count == 1,
                   let issueID = selectedIDs.first,
                   let issue = flatIssues()[issueID] {
                    Button {
                        editIssue = issue
                    } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .help("Edit this issue")
                }

                // Status menu (single selection only)
                if selectedIDs.count == 1 {
                    let currentStatus = panelContents.first?.status ?? "open"
                    Menu {
                        Button {
                            Task { await changeStatus(id: Array(selectedIDs)[0], newStatus: "open") }
                        } label: {
                            HStack {
                                Text("Open")
                                if currentStatus == "open" { Spacer(); Image(systemName: "checkmark") }
                            }
                        }
                        Button {
                            Task { await changeStatus(id: Array(selectedIDs)[0], newStatus: "in_progress") }
                        } label: {
                            HStack {
                                Text("In Progress")
                                if currentStatus == "in_progress" { Spacer(); Image(systemName: "checkmark") }
                            }
                        }
                        Button {
                            Task { await changeStatus(id: Array(selectedIDs)[0], newStatus: "blocked") }
                        } label: {
                            HStack {
                                Text("Blocked")
                                if currentStatus == "blocked" { Spacer(); Image(systemName: "checkmark") }
                            }
                        }
                        Button {
                            Task { await changeStatus(id: Array(selectedIDs)[0], newStatus: "deferred") }
                        } label: {
                            HStack {
                                Text("Deferred")
                                if currentStatus == "deferred" { Spacer(); Image(systemName: "checkmark") }
                            }
                        }
                        Button {
                            Task { await changeStatus(id: Array(selectedIDs)[0], newStatus: "closed") }
                        } label: {
                            HStack {
                                Text("Closed")
                                if currentStatus == "closed" { Spacer(); Image(systemName: "checkmark") }
                            }
                        }
                    } label: {
                        Label("Status", systemImage: "circle.fill")
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(isChangingStatus)
                    .help("Change issue status")
                }

                if !panelContents.isEmpty && !panelLoading {
                    Button {
                        let markdown = panelContents.map { detailToMarkdown($0) }.joined(separator: "\n\n---\n\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(markdown, forType: .string)
                    } label: {
                        Label("Copy", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .help("Copy loaded details as Markdown")
                }
                Button {
                    for id in selectedIDs { panelComments[id] = nil }
                    refreshPanel()
                } label: {
                    if panelLoading {
                        ProgressView().scaleEffect(0.7)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.bordered).controlSize(.small)
                .disabled(panelLoading || selectedIDs.isEmpty)
                .help("Refresh detail panel")
            }
            .padding(.horizontal).padding(.vertical, 8)
            .background(.bar)

            Divider()

            if selectedIDs.isEmpty {
                VStack {
                    Text("Select an issue to view details")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if panelLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Loading... (\(panelLoadingProgress)/\(selectedIDs.count))")
                        .foregroundStyle(.secondary).font(.subheadline)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = panelError {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 28)).foregroundStyle(.orange)
                    Text(err)
                        .foregroundStyle(.secondary).font(.caption)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                }
                .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if panelContents.isEmpty {
                // Brief transitional state while debounce fires
                VStack { ProgressView() }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                reviewBar
                Divider()
                detailCards
            }
        }
    }

    /// The failed refresh's message, which a tooltip wouldn't let you copy.
    private func refreshErrorDetails(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Last refresh failed; showing earlier data.").font(.headline)
            Text(error)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding()
        .frame(width: 360, alignment: .leading)
    }

    /// The selected issues' cards. Separate from detailPanel to keep the type-checker fast.
    private var detailCards: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(panelContents, id: \.id) { detail in
                        IssueDetailCard(detail: detail,
                                        onEdit: { openEditor(for: detail.id) },
                                        findTerm: panelFind,
                                        needsYouMode: needsYouAlways || needsYouIDs.contains(detail.id),
                                        workingDirectory: workingDirectory,
                                        onNotesAppended: { refreshAfterOwnChange() })
                            .environment(\.findNavigator, findNavigator)
                            .onAppear {
                                visibleCardIDs.insert(detail.id)
                                requestComments(detail.id)
                            }
                            .onDisappear {
                                visibleCardIDs.remove(detail.id)
                                commentQueue.removeAll { $0 == detail.id }
                            }
                        if detail.id != panelContents.last?.id {
                            Divider().padding(.vertical, 4)
                        }
                    }
                }
            }
            .onAppear { findNavigator.scrollToCard = { proxy.scrollTo($0, anchor: $1) } }
        }
    }

    // MARK: - Review Bar (detail panel)

    /// Find-in-details field, the "Needs you" toggle and review settings, above the cards.
    private var reviewBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            reviewBarFirstRow
            if !panelFind.isEmpty && reviewBarIsNarrow {
                HStack(spacing: 4) { findMatchControls }
            }
        }
        .padding(.horizontal).padding(.vertical, 5)
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { reviewBarWidth = geo.size.width }
                    .onChange(of: geo.size.width) { reviewBarWidth = $0 }
            }
        }
        .background {
            // ⌥⌘F focuses the find field (⌘F belongs to the issue list's search)
            Button("Find in Details") { focusOrSelectAll($panelFindFocused) }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .opacity(0).frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }

    /// Too narrow for the match controls beside the find field, so they get their own row.
    private var reviewBarIsNarrow: Bool { reviewBarWidth < (needsYouAlways ? 440 : 400) }

    private var reviewBarFirstRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "text.magnifyingglass").foregroundStyle(.secondary)
                TextField("Find in details", text: $panelFind)
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                    .focused($panelFindFocused)
                    .onExitCommand { panelFind = "" }
                    .onSubmit { findNavigator.move(forward: true, units: panelFindUnits) }
                    .onChange(of: panelFind) { findNavigator.reset(term: $0) }
                if !panelFind.isEmpty && !reviewBarIsNarrow { findMatchControls }
            }
            Spacer(minLength: 4)
            needsYouMenu
            Button {
                showReviewSettings.toggle()
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .help("Review settings: reply initials, Claude brief, model")
            .popover(isPresented: $showReviewSettings, arrowEdge: .bottom) {
                ReviewSettingsView()
            }
        }
    }

    /// The match count, previous/next and clear buttons. Separate from reviewBar to keep the
    /// type-checker fast (see bt-kch).
    @ViewBuilder
    private var findMatchControls: some View {
        let units = panelFindUnits
        let count = findNavigator.total(units)
        Text(findCountLabel(count, at: findNavigator.ordinal(units)))
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            .fixedSize()
        Button { findNavigator.move(forward: false, units: units) } label: {
            Image(systemName: "chevron.up")
        }
        .buttonStyle(.borderless).disabled(count == 0)
        .keyboardShortcut("g", modifiers: [.command, .shift])
        .help("Previous match (\u{21E7}\u{2318}G)")
        Button { findNavigator.move(forward: true, units: units) } label: {
            Image(systemName: "chevron.down")
        }
        .buttonStyle(.borderless).disabled(count == 0)
        .keyboardShortcut("g", modifiers: .command)
        .help("Next match (Return or \u{2318}G)")
        Button { panelFind = "" } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
    }

    private var panelFindUnits: [FindUnit] { findUnits(panelFind, in: panelContents) }

    private func findCountLabel(_ count: Int, at ordinal: Int?) -> String {
        if count == 0 { return "No matches" }
        if let ordinal { return "\(ordinal) of \(count)" }
        return count == 1 ? "1 match" : "\(count) matches"
    }

    /// True when "Needs you" is on for every issue shown in the panel.
    private var needsYouShown: Bool {
        needsYouAlways || (!panelContents.isEmpty && panelContents.allSatisfy { needsYouIDs.contains($0.id) })
    }

    /// Click: turn "Needs you" on or off for the issues shown. Menu: Always, for every issue.
    private var needsYouMenu: some View {
        Menu {
            Button(needsYouShown && !needsYouAlways ? "Hide for These Issues" : "Show for These Issues") {
                toggleNeedsYouForShown()
            }
            .disabled(needsYouAlways)
            Toggle("Always Show", isOn: $needsYouAlways)
        } label: {
            Label(needsYouAlways && reviewBarWidth >= 340 ? "Needs you: Always" : "Needs you",
                  systemImage: needsYouShown ? "person.fill.questionmark" : "person.badge.clock")
        } primaryAction: {
            toggleNeedsYouForShown()
        }
        .menuStyle(.borderedButton)
        .controlSize(.small)
        .fixedSize()
        .help(needsYouShown
              ? "Questions and decisions waiting on you are shown (click to hide; menu for Always)"
              : "Show questions and decisions waiting on you for these issues (menu for Always)")
    }

    private func toggleNeedsYouForShown() {
        let shown = Set(panelContents.map(\.id))
        if needsYouShown {
            needsYouAlways = false
            needsYouIDs.subtract(shown)
        } else {
            needsYouIDs.formUnion(shown)
        }
    }

    // MARK: - Filter Bar

    private var filterBar: some View {
        HStack(spacing: 8) {
            // N.B. explicit frame height prevents Menu(borderlessButton) from expanding the bar
            StatusFilterMenu(selectedStatuses: setBinding($selectedStatusesJSON), isIgnored: isIDSearchIgnoringFilters)
            PriorityFilterMenu(selectedPriorities: setBinding($selectedPrioritiesJSON), isIgnored: isIDSearchIgnoringFilters)
            TypeFilterMenu(excludedTypes: setBinding($excludedTypesJSON), types: menuTypes, isIgnored: isIDSearchIgnoringFilters)
            LabelFilterMenu(selectedLabels: setBinding($selectedLabelsJSON), labels: menuLabels, isIgnored: isIDSearchIgnoringFilters)
            SortMenu(sort: $issueSort, grouping: $issueGrouping)
            Spacer()
            HStack(spacing: 0) {
                // Leading separator to visually separate from left-side filter menus
                Rectangle().frame(width: 0.5).foregroundStyle(.separator)

                // Scope picker — label is plain text; borderlessButton adds its own chevron
                Menu {
                    ForEach(SearchScope.allCases, id: \.self) { scope in
                        Button(scope.rawValue) { searchScope = scope }
                    }
                } label: {
                    Text(searchScope.rawValue).font(.subheadline)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(maxHeight: .infinity)

                // Mid separator between scope and search field
                Rectangle().frame(width: 0.5).foregroundStyle(.separator)

                // Search field + clear button
                HStack(spacing: 4) {
                    // Placeholder must fit the 180pt field (~28 characters at this size)
                    TextField(searchScope == .id ? "IDs, comma separated\u{2026}" : "Search\u{2026}",
                              text: $titleSearch)
                        .textFieldStyle(.plain)
                        .font(.subheadline)
                        .focused($searchFocused)
                        .help(searchScope == .id ? "Search for several IDs, separated by commas or spaces" : "")
                    if !titleSearch.isEmpty {
                        Button { titleSearch = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .frame(width: 180, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(.bar)
        .background {
            // ⌘F focuses the search field (a keyboard shortcut needs a button to hang on),
            // or selects its text when it already has focus
            Button("Find") { focusOrSelectAll($searchFocused) }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0).frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Helpers

    private func setBinding(_ json: Binding<String>) -> Binding<Set<String>> {
        Binding(get: { decodeIDSet(json.wrappedValue) },
                set: { json.wrappedValue = encodeIDSet($0) })
    }

    /// The Type menu's entries: the usual types, the ones `bd types` lists, and any an issue has.
    private var menuTypes: [String] { knownTypes }

    /// The Label menu's entries: labels on issues, plus ticked ones no issue has now.
    private var menuLabels: [String] {
        knownLabels + selectedLabels.subtracting(knownLabels).sorted()
    }

    private func updateKnownTypes(_ flat: [BeadsIssue]? = nil) {
        var names = ["bug", "feature", "task", "epic", "chore", "decision"]
        for t in bdTypes where !names.contains(t) { names.append(t) }
        let used = Set((flat ?? workspace.issues).compactMap(\.issueType))
        for t in used.sorted() where !names.contains(t) { names.append(t) }
        if names != knownTypes { knownTypes = names }
    }

    /// Focuses a find field; if it already has focus (so setting it again does nothing), selects
    /// its whole text instead, as ⌘F does in other Mac apps.
    private func focusOrSelectAll(_ focus: FocusState<Bool>.Binding) {
        if focus.wrappedValue {
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        } else {
            focus.wrappedValue = true
        }
    }

    private func emptyState(icon: String, title: String, message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 40)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 300)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func copyDetailsAsMarkdown(ids: [String]) async {
        guard !ids.isEmpty else { return }
        let issueMap = flatIssues()
        let dir = activeDirectory
        isCopyingDetails = true
        showCopied = false
        var results: [(String, String, String)] = []
        await withTaskGroup(of: (String, String, String)?.self) { group in
            for id in ids {
                let title = issueMap[id]?.title ?? id
                group.addTask {
                    guard let text = try? BeadsRunner.show(id: id, workingDirectory: dir) else { return nil }
                    return (id, title, text)
                }
            }
            for await result in group {
                if let r = result { results.append(r) }
            }
        }
        let ordered = ids.compactMap { id in results.first { $0.0 == id } }
        let markdown = ordered.map { "# \($0.0): \($0.1)\n\($0.2)" }.joined(separator: "\n\n---\n\n")
        await MainActor.run {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(markdown, forType: .string)
            isCopyingDetails = false
            showCopied = true
        }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        await MainActor.run { showCopied = false }
    }

    /// Opens the edit sheet for an issue (detail-panel card, or double-click in the list). Looked
    /// up in the store so it works for any selected issue, including one filtered out since.
    private func openEditor(for id: String) {
        if let issue = workspace.issues.first(where: { $0.id == id }) { editIssue = issue }
    }

    /// Shows the selected issues from the store at once, then fetches comments for the cards
    /// on screen where missing or stale. Falls back to `bd show` for issues the store
    /// doesn't have yet (first load still running).
    private func refreshPanel() {
        let ids = Array(selectedIDs)
        guard !ids.isEmpty else { panelContents = []; return }
        guard let store, ids.allSatisfy({ store.detail(for: $0, comments: nil) != nil }) else {
            let dir = activeDirectory
            panelFallbackTask?.cancel()
            panelFallbackTask = Task { await loadPanelDetails(ids: ids, dir: dir) }
            return
        }
        panelFallbackTask?.cancel()
        panelFallbackTask = nil
        panelError = nil
        panelLoading = false
        let details = ids.compactMap { store.detail(for: $0, comments: panelComments[$0]?.comments) }
        panelContents = details

        for detail in details where visibleCardIDs.contains(detail.id) {
            requestComments(detail.id)
        }
    }

    /// Whether the panel's copy of an issue's comments is missing or older than the store's
    /// issue (a new comment bumps updated_at). Strictly newer: equal never refetches, so the
    /// fetch → refresh cycle can't loop.
    private func commentsAreStale(_ id: String) -> Bool {
        guard let fetched = panelComments[id] else { return true }
        guard let current = store?.detail(for: id, comments: nil) else { return false }
        return current.updatedAt > fetched.updatedAt
    }

    /// Queues a comment fetch for a card on screen, if needed and not already queued/running.
    private func requestComments(_ id: String) {
        guard commentsAreStale(id), !commentFetches.contains(id), !commentQueue.contains(id) else { return }
        commentQueue.append(id)
        startCommentFetches()
    }

    /// Starts queued fetches up to the limit, skipping cards that have left the screen (rapid
    /// selection changes leave stale entries behind).
    private func startCommentFetches() {
        // The attached store's path, not `workingDirectory`: this can run from an onChange
        // closure, whose struct copy still holds the previous directory (GUIDELINES #5).
        guard let dir = store?.path else { return }
        while commentFetches.count < Self.maxCommentFetches, !commentQueue.isEmpty {
            let id = commentQueue.removeFirst()
            guard visibleCardIDs.contains(id), commentsAreStale(id) else { continue }
            commentFetches.insert(id)
            Task {
                let fetched = try? await Task.detached(priority: .userInitiated) {
                    try BeadsRunner.showDetail(id: id, workingDirectory: dir)
                }.value
                commentFetches.remove(id)
                if let fetched {
                    panelComments[id] = FetchedComments(updatedAt: fetched.updatedAt,
                                                        comments: fetched.comments ?? [])
                    schedulePanelRefresh()
                }
                startCommentFetches()
            }
        }
    }

    /// Coalesces fetch results into one panel rebuild instead of one per result.
    private func schedulePanelRefresh() {
        guard !panelRefreshPending else { return }
        panelRefreshPending = true
        Task {
            try? await Task.sleep(nanoseconds: 150_000_000)
            panelRefreshPending = false
            refreshPanel()
        }
    }

    /// Full `bd show` per selected issue; only used before the store has loaded. The result is
    /// dropped if refreshPanel() cancelled it (store now serving) or the selection changed.
    private func loadPanelDetails(ids: [String], dir: String) async {
        panelLoading = true; panelLoadingProgress = 0; panelError = nil
        var results: [(String, BeadsIssueDetail)] = []
        await withTaskGroup(of: (String, BeadsIssueDetail)?.self) { group in
            for id in ids {
                group.addTask {
                    guard let detail = try? BeadsRunner.showDetail(id: id, workingDirectory: dir) else { return nil }
                    return (id, detail)
                }
            }
            for await result in group {
                if let r = result {
                    results.append(r)
                    await MainActor.run { panelLoadingProgress += 1 }
                }
            }
        }
        guard !Task.isCancelled, Set(ids) == selectedIDs else { return }
        panelContents = ids.compactMap { id in results.first { $0.0 == id }?.1 }
        panelLoading = false
    }

    private func detailToMarkdown(_ detail: BeadsIssueDetail) -> String {
        var parts: [String] = []
        parts.append("# \(detail.id): \(detail.title)")
        parts.append("Status: \(detail.status) \u{00B7} Priority: P\(detail.priority)" +
            (detail.issueType.map { " \u{00B7} \($0)" } ?? ""))
        if let desc = detail.description, !desc.isEmpty { parts.append("## Description\n\(desc)") }
        if let ac = detail.acceptanceCriteria, !ac.isEmpty { parts.append("## Acceptance Criteria\n\(ac)") }
        if let notes = detail.notes, !notes.isEmpty { parts.append("## Notes\n\(notes)") }
        return parts.joined(separator: "\n\n")
    }

    private func flatIssues(_ list: [BeadsIssue]? = nil) -> [String: BeadsIssue] {
        var map: [String: BeadsIssue] = [:]
        func walk(_ items: [BeadsIssue]) {
            for i in items { map[i.id] = i; if let c = i.children { walk(c) } }
        }
        walk(list ?? issues)
        return map
    }

    private func claimIssue(_ issue: BeadsIssue) async {
        let dir = activeDirectory
        do {
            try await Task.detached(priority: .userInitiated) {
                try BeadsRunner.claim(id: issue.id, workingDirectory: dir)
            }.value
            refreshAfterOwnChange()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func closeIssue(_ issue: BeadsIssue) async {
        let dir = activeDirectory
        do {
            try await Task.detached(priority: .userInitiated) {
                try BeadsRunner.close(id: issue.id, workingDirectory: dir)
            }.value
            refreshAfterOwnChange()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func changeStatus(id: String, newStatus: String) async {
        let dir = activeDirectory
        isChangingStatus = true
        showStatusChanged = false
        do {
            try await Task.detached(priority: .userInitiated) {
                try BeadsRunner.setStatus(id: id, status: newStatus, workingDirectory: dir)
            }.value
            refreshAfterOwnChange()   // the change's event updates the store and the panel
            showStatusChanged = true
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            showStatusChanged = false
        } catch {
            errorMessage = error.localizedDescription
        }
        isChangingStatus = false
    }

    /// After a change made from this window: when live, the change's own journal event
    /// updates the store, so there's nothing to re-read (see WorkspaceStore.expectOwnChange).
    private func refreshAfterOwnChange() {
        store?.expectOwnChange()
    }

    /// Builds the displayed tree from the store's flat list and comments (or `flat` and
    /// `comments`, when called with a value that's about to be published) and prunes persisted selection/expansion to the
    /// IDs still shown. Cheap (in-memory), so it runs on every filter edit and store update.
    private func applyLocalFilters(_ flat: [BeadsIssue]? = nil, comments: [String: [String: String]]? = nil) {
        let source = flat ?? workspace.issues
        let labels = Array(Set(source.flatMap { $0.labels ?? [] })).sorted()
        if labels != knownLabels { knownLabels = labels }
        updateKnownTypes(source)
        let comments = comments ?? workspace.comments
        let filters = currentFilterSets(comments: comments)
        let shown = addingContextParents(source) { passesLocalFilters($0, filters) }
        let tree = BeadsRunner.buildTree(sortedForDisplay(shown))
        issues = tree
        issueGroups = groupedIssues(tree, by: issueGrouping, types: knownTypes)
        let validIDs = Set(shown.map(\.id))
        totalIssueCount = shown.filter { !$0.isContext }.count
        topLevelIssueCount = tree.filter { !$0.isContext }.count

        // Until the store has loaded, the list is empty for lack of data, not because the
        // saved IDs are gone; pruning now would wipe the persisted expansion state.
        // Likewise while a comment search waits for the comments.
        guard store?.hasLoaded == true, !(isSearchingComments && comments == nil) else { return }

        // Clean up persisted state (remove IDs that no longer exist).
        // Restore selection from SceneStorage (after issues are loaded)
        let restoredSelection = decodeIDSet(selectedIDsJSON).intersection(validIDs)
        if restoredSelection != selectedIDs { selectedIDs = restoredSelection }

        // Clean up expanded IDs
        let keptExpanded = expandedIDs.intersection(validIDs)
        if keptExpanded != expandedIDs { expandedIDs = keptExpanded }
        let keptCollapsed = collapsedContextIDs.intersection(validIDs)
        if keptCollapsed != collapsedContextIDs { collapsedContextIDs = keptCollapsed }

        // Persist cleaned selection back to SceneStorage
        selectedIDsJSON = encodeIDSet(selectedIDs)
    }
    
    // MARK: - Issue Tree Rendering
    
    private func issueTreeNode(_ issue: BeadsIssue) -> some View {
        IssueTreeNode(issue: issue,
                      expandedIDs: expandedIDs,
                      collapsedContextIDs: collapsedContextIDs,
                      showDetailPanel: showDetailPanel,
                      copiedID: copiedID,
                      setExpanded: { issue, isExpanded in
                          if issue.isContext {
                              if isExpanded { collapsedContextIDs.remove(issue.id) }
                              else { collapsedContextIDs.insert(issue.id) }
                          } else if isExpanded {
                              expandedIDs.insert(issue.id)
                          } else {
                              expandedIDs.remove(issue.id)
                          }
                      },
                      row: { issueRowContent($0) })
    }
    
    @ViewBuilder
    private func issueRowContent(_ issue: BeadsIssue) -> some View {
        IssueRow(issue: issue, copiedID: $copiedID,
                 showDetailPanel: showDetailPanel,
                 onEdit: { editIssue = issue },
                 onShowDetail: { detailIssue = issue },
                 onClaim: { Task { await claimIssue(issue) } },
                 onClose: { Task { await closeIssue(issue) } },
                 onCopyDetails: {
                     let ids: [String]
                     if selectedIDs.contains(issue.id) {
                         ids = Array(selectedIDs)
                     } else {
                         ids = [issue.id]
                     }
                     Task { await copyDetailsAsMarkdown(ids: ids) }
                 })
    }
    
    // MARK: - SceneStorage Helpers
    
    private func encodeIDSet(_ set: Set<String>) -> String {
        guard let data = try? JSONEncoder().encode(Array(set).sorted()),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }
    
    private func decodeIDSet(_ json: String) -> Set<String> {
        guard let data = json.data(using: .utf8),
              let array = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return Set(array)
    }
}

// MARK: - Issue Tree Node

/// One issue row and, when it has children, its expandable subtree. A concrete recursive
/// view type (not AnyView) so List keeps each row's identity. The node itself must not be
/// `.equatable()`: wrapped in an EquatableView, List no longer sees the DisclosureGroup and
/// drops the outline (no disclosure triangle, children never shown). The skip-redraw
/// comparison lives on each row's content instead (IssueRowSlot).
private struct IssueTreeNode<Row: View>: View {
    let issue: BeadsIssue
    let expandedIDs: Set<String>
    let collapsedContextIDs: Set<String>
    let showDetailPanel: Bool
    let copiedID: String?
    let setExpanded: (BeadsIssue, Bool) -> Void
    @ViewBuilder let row: (BeadsIssue) -> Row

    var body: some View {
        if let children = issue.children, !children.isEmpty {
            DisclosureGroup(
                isExpanded: Binding(
                    get: { issue.isContext ? !collapsedContextIDs.contains(issue.id) : expandedIDs.contains(issue.id) },
                    set: { setExpanded(issue, $0) }
                )
            ) {
                ForEach(children) { child in
                    IssueTreeNode(issue: child, expandedIDs: expandedIDs,
                                  collapsedContextIDs: collapsedContextIDs,
                                  showDetailPanel: showDetailPanel, copiedID: copiedID,
                                  setExpanded: setExpanded, row: row)
                }
            } label: {
                slot
            }
        } else {
            slot
        }
    }

    private var slot: some View {
        IssueRowSlot(issue: issue, showDetailPanel: showDetailPanel, copiedID: copiedID, row: row)
            .equatable()
    }
}

/// A row's content, re-rendered only when what it displays changes, so a store update
/// redraws just the rows whose issues changed.
private struct IssueRowSlot<Row: View>: View, Equatable {
    let issue: BeadsIssue
    let showDetailPanel: Bool
    let copiedID: String?
    @ViewBuilder let row: (BeadsIssue) -> Row

    // The closure is left out: row actions act on IssueListView state at call time, so an
    // unchanged row's previous closures stay correct.
    static func == (a: Self, b: Self) -> Bool {
        a.issue == b.issue && a.showDetailPanel == b.showDetailPanel && a.copiedID == b.copiedID
    }

    var body: some View { row(issue) }
}

// MARK: - Sort Menu

private struct SortMenu: View {
    @Binding var sort: IssueSort
    @Binding var grouping: IssueGrouping

    var body: some View {
        Menu {
            Picker("Sort By", selection: $sort) {
                ForEach(IssueSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("Group By", selection: $grouping) {
                ForEach(IssueGrouping.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label(grouping == .none ? sort.rawValue : "\(sort.rawValue) \u{00B7} \(grouping.rawValue)",
                  systemImage: "arrow.up.arrow.down")
                .font(.subheadline)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .controlSize(.regular)
        .help("Sort and group the list (children stay under their parent)")
    }
}

// MARK: - Status Filter Menu

/// Tooltip for a filter menu while an ID search is active: the search shows every status,
/// priority and type. The menu's selection is kept (and can still be edited) and applies
/// again once the search is cleared or the scope changes.
private let filterIgnoredHelp = "Searching by ID ignores the status, priority and type filters. They apply again when the search is cleared."

private struct StatusFilterMenu: View {
    @Binding var selectedStatuses: Set<String>
    /// See `filterIgnoredHelp`.
    var isIgnored = false

    private let statuses: [(value: String, display: String)] = [
        ("open",        "Open"),
        ("in_progress", "In Progress"),
        ("blocked",     "Blocked"),
        ("deferred",    "Deferred"),
        ("closed",      "Closed"),
    ]
    private var allSet: Set<String> { Set(statuses.map(\.value)) }

    private var label: String {
        if isIgnored || selectedStatuses.isEmpty || selectedStatuses == allSet { return "All Statuses" }
        if selectedStatuses.count == 1,
           let name = statuses.first(where: { selectedStatuses.contains($0.value) })?.display {
            return name
        }
        return "\(selectedStatuses.count) Statuses"
    }

    var body: some View {
        Menu {
            Toggle(isOn: Binding(
                get: { selectedStatuses.isEmpty || selectedStatuses == allSet },
                set: { on in if on { selectedStatuses = allSet } }
            )) {
                Text("All Statuses")
            }
            Divider()
            ForEach(statuses, id: \.value) { item in
                Toggle(isOn: Binding(
                    get: { selectedStatuses.contains(item.value) },
                    set: { on in
                        if on { selectedStatuses.insert(item.value) }
                        else  { selectedStatuses.remove(item.value) }
                    }
                )) {
                    Text(item.display)
                }
            }
        } label: {
            Label(label, systemImage: "line.3.horizontal.decrease.circle")
                .font(.subheadline)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .controlSize(.regular)
        .opacity(isIgnored ? 0.5 : 1)
        .help(isIgnored ? filterIgnoredHelp : "")
    }
}

// MARK: - Priority Filter Menu

private struct PriorityFilterMenu: View {
    @Binding var selectedPriorities: Set<String>
    /// See `filterIgnoredHelp`.
    var isIgnored = false

    private let priorities: [(value: String, display: String)] = [
        ("0", "P0 \u{2014} Critical"),
        ("1", "P1 \u{2014} High"),
        ("2", "P2 \u{2014} Normal"),
        ("3", "P3 \u{2014} Low"),
        ("4", "P4 \u{2014} Trivial"),
    ]
    private var allSet: Set<String> { Set(priorities.map(\.value)) }

    private var label: String {
        if isIgnored || selectedPriorities.isEmpty || selectedPriorities == allSet { return "Priority" }
        if selectedPriorities.count == 1 { return "P" + selectedPriorities.first! }
        let sorted = selectedPriorities.compactMap { Int($0) }.sorted()
        let isContiguous = !sorted.isEmpty && sorted.last! - sorted.first! + 1 == sorted.count
        if isContiguous { return "P\(sorted.first!)\u{2013}P\(sorted.last!)" }
        return "\(selectedPriorities.count) Priorities"
    }

    var body: some View {
        Menu {
            Toggle(isOn: Binding(
                get: { selectedPriorities.isEmpty || selectedPriorities == allSet },
                set: { on in if on { selectedPriorities = allSet } }
            )) {
                Text("All Priorities")
            }
            Divider()
            ForEach(priorities, id: \.value) { item in
                Toggle(isOn: Binding(
                    get: { selectedPriorities.contains(item.value) },
                    set: { on in
                        if on { selectedPriorities.insert(item.value) }
                        else  { selectedPriorities.remove(item.value) }
                    }
                )) {
                    Text(item.display)
                }
            }
        } label: {
            Label(label, systemImage: "flag")
                .font(.subheadline)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .controlSize(.regular)
        .opacity(isIgnored ? 0.5 : 1)
        .help(isIgnored ? filterIgnoredHelp : "")
    }
}

// MARK: - Type Filter Menu

private struct TypeFilterMenu: View {
    /// Types hidden; empty shows every type.
    @Binding var excludedTypes: Set<String>
    let types: [String]
    /// See `filterIgnoredHelp`.
    var isIgnored = false

    private var label: String {
        let shown = types.filter { !excludedTypes.contains($0) }
        if isIgnored || excludedTypes.isEmpty { return "Type" }
        if shown.count == 1 { return shown[0].capitalized }
        return "\(shown.count) Types"
    }

    var body: some View {
        Menu {
            Toggle(isOn: Binding(
                get: { excludedTypes.isEmpty },
                set: { on in if on { excludedTypes = [] } }
            )) {
                Text("All Types")
            }
            Divider()
            ForEach(types, id: \.self) { name in
                Toggle(isOn: Binding(
                    get: { !excludedTypes.contains(name) },
                    set: { on in
                        if on { excludedTypes.remove(name) }
                        else  { excludedTypes.insert(name) }
                    }
                )) {
                    Text(name.capitalized)
                }
            }
        } label: {
            Label(label, systemImage: "tag")
                .font(.subheadline)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .controlSize(.regular)
        .opacity(isIgnored ? 0.5 : 1)
        .help(isIgnored ? filterIgnoredHelp : "")
    }
}

// MARK: - Label Filter Menu

/// Shows issues that have any of the ticked labels. The labels come from the issues loaded.
private struct LabelFilterMenu: View {
    @Binding var selectedLabels: Set<String>
    let labels: [String]
    /// See `filterIgnoredHelp`.
    var isIgnored = false

    private var label: String {
        if isIgnored || selectedLabels.isEmpty { return "Label" }
        if selectedLabels.count == 1, let one = selectedLabels.first { return one }
        return "\(selectedLabels.count) Labels"
    }

    var body: some View {
        Menu {
            Toggle(isOn: Binding(
                get: { selectedLabels.isEmpty },
                set: { on in if on { selectedLabels = [] } }
            )) {
                Text("Any Label")
            }
            Divider()
            if labels.isEmpty {
                Text("No labels in use")
            }
            ForEach(labels, id: \.self) { name in
                Toggle(isOn: Binding(
                    get: { selectedLabels.contains(name) },
                    set: { on in
                        if on { selectedLabels.insert(name) }
                        else  { selectedLabels.remove(name) }
                    }
                )) {
                    Text(name)
                }
            }
        } label: {
            Label(label, systemImage: "number")
                .font(.subheadline)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .controlSize(.regular)
        .opacity(isIgnored ? 0.5 : 1)
        .help(isIgnored ? filterIgnoredHelp : "Show issues with any of the ticked labels")
    }
}

// MARK: - Issue Detail Card (rich panel renderer)

struct IssueDetailCard: View {
    let detail: BeadsIssueDetail
    var onEdit: (() -> Void)? = nil
    var findTerm: String = ""
    var needsYouMode = false
    /// When set, the card offers replies and notes, appended to Notes in this workspace.
    var workingDirectory: String? = nil
    var onNotesAppended: (() -> Void)? = nil
    @ObservedObject private var replies = ReplyDraftStore.shared
    /// The draft just opened from this card, whose editor takes the focus.
    @State private var openedReply: ObjectIdentifier? = nil
    @State private var describingChanges = false
    /// The Needs-you item (`ReviewItem.id`) whose quick chat is open.
    @State private var askingAbout: String? = nil
    /// Describe changes was opened by its button, rather than again for a kept request.
    @State private var describeTakesFocus = false
    @AppStorage("replyInitials") private var storedInitials: String = ""
    @AppStorage("needsYouSource") private var needsYouSource: String = "rules"
    @ObservedObject private var ai = NeedsYouAI.shared
    @State private var isRecording = false
    @State private var showAnswered = false
    @State private var recordError: String? = nil

    private var usesAI: Bool { needsYouSource == "haiku" }

    private var reviewItems: [ReviewItem] {
        guard needsYouMode else { return [] }
        if usesAI {
            return ai.brief(for: detail)?.items ?? []
        }
        return heuristicReviewItems(detail, initials: replyInitials(storedInitials))
    }

    /// Quotes to highlight in a section: the items still waiting on you.
    private func flagged(_ section: String, in items: [ReviewItem]) -> [String] {
        items.filter { $0.section == section && !isAnswered($0, notes: detail.notes) }.map(\.quote)
    }

    private var replyDrafts: [ReplyDraft] {
        guard let dir = workingDirectory else { return [] }
        return replies.drafts(workspace: dir, issueID: detail.id)
    }

    /// Drafts with no question on the card to sit under: notes, and replies whose question is
    /// not shown (Needs you is off or uses Claude, or the question's text has changed).
    private func looseDrafts(_ items: [ReviewItem]) -> [ReplyDraft] {
        let shown = needsYouMode && !usesAI ? Set(items.map(\.id)) : []
        return replyDrafts.filter { draft in draft.item.map { !shown.contains($0) } ?? true }
    }

    private func openReply(to item: ReviewItem? = nil) {
        guard let dir = workingDirectory else { return }
        openedReply = ObjectIdentifier(replies.open(workspace: dir, issueID: detail.id, item: item?.id,
                                                    ref: item?.replyRef, label: item?.label))
    }

    private func replyEditor(_ draft: ReplyDraft) -> some View {
        NoteReplyEditor(draft: draft, initials: replyInitials(storedInitials),
                        takesFocus: openedReply == ObjectIdentifier(draft),
                        onSubmit: { try await appendReply($0, ref: draft.ref, label: draft.label) })
    }

    private func appendReply(_ answer: String, ref: String?, label: String? = nil) async throws {
        try await appendToNotes([formatReply(answer, ref: ref, label: label, initials: replyInitials(storedInitials))])
    }

    /// Appends the lines to Notes in one `bd update`, so the issue changes (and its events
    /// arrive) once however many answers are recorded.
    private func appendToNotes(_ lines: [String]) async throws {
        guard let dir = workingDirectory, !lines.isEmpty else { return }
        let id = detail.id
        // A blank line between entries keeps replies readable in the rendered Notes.
        let body = lines.joined(separator: "\n\n")
        let text = (detail.notes ?? "").isEmpty ? body : "\n" + body
        try await Task.detached { try BeadsRunner.appendNotes(id: id, text: text, workingDirectory: dir) }.value
        onNotesAppended?()
    }

    /// Brief items with a drafted answer, in brief order.
    private func draftedItems(_ items: [ReviewItem]) -> [(ReviewItem, DraftAnswer)] {
        items.compactMap { item in
            let draft = ai.draft(detail.id, item.id)
            return draft.text.isEmpty ? nil : (item, draft)
        }
    }

    /// An option's suggested updates, checked against the issue as it is now (ones that would
    /// change nothing are dropped).
    private func optionChanges(_ option: ReviewOption) -> [UpdateAction] {
        FreeformUpdate.check(option.changes.map(\.raw), detail: detail, titles: [:]).actions
    }

    /// The ticked updates of the drafted answers' chosen options, once each, in run order.
    private func chosenChanges(_ drafted: [(ReviewItem, DraftAnswer)]) -> [UpdateAction] {
        var seen = Set<String>()
        let all = drafted.flatMap { item, draft -> [UpdateAction] in
            guard let option = item.options.first(where: { $0.label == draft.choice }) else { return [] }
            return optionChanges(option).filter { !draft.unticked.contains($0.summary) }
        }
        return FreeformUpdate.ordered(all.filter { seen.insert($0.summary).inserted })
    }

    private func recordAnswers(_ items: [ReviewItem]) {
        let drafted = draftedItems(items)
        let initials = replyInitials(storedInitials)
        let lines = drafted.map { formatReply($0.1.text, ref: $0.0.replyRef, label: $0.0.label, initials: initials) }
        let changes = chosenChanges(drafted)
        let issueID = detail.id
        let d = detail
        isRecording = true
        ai.setRecording(issueID, true)
        recordError = nil
        Task {
            // The updates go first, one bd command each; a failure doesn't stop the rest or the
            // answers. They don't change the brief's content, so only the Notes append below
            // brings a new brief.
            var failures: [String] = []
            if let dir = workingDirectory {
                for a in changes {
                    do {
                        try await Task.detached { try FreeformUpdate.apply(a, to: d, workingDirectory: dir) }.value
                    } catch {
                        failures.append("\(a.summary): \(error.localizedDescription)")
                    }
                }
            }
            // Marked before appending: the change's event can arrive before the append returns.
            ai.refreshAfterNextChange(issueID)
            do {
                try await appendToNotes(lines)
                ai.clearDrafts(issueID, drafted.map { $0.0.id })
            } catch {
                ai.refreshAfterNextChange(issueID, false)
                failures.append(error.localizedDescription)
                if !changes.isEmpty { onNotesAppended?() }   // still show the changes that were made
            }
            ai.setRecording(issueID, false)
            recordError = failures.isEmpty ? nil : failures.joined(separator: "\n")
            isRecording = false
        }
    }

    private func dueColor(from isoString: String) -> Color {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var date = formatter.date(from: isoString)
        if date == nil {
            formatter.formatOptions = [.withInternetDateTime]
            date = formatter.date(from: isoString)
        }
        guard let dueDate = date else { return .primary }
        
        let now = Date()
        let interval = dueDate.timeIntervalSince(now)
        
        if interval < 0 {
            return .red  // Overdue
        } else if interval < 172800 {  // 48 hours
            return .orange  // Due soon
        }
        return .primary  // Normal
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header: ID + title
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Text(detail.id)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(detail.id, forType: .string)
                        } label: {
                            Image(systemName: "doc.on.clipboard")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Copy issue ID")
                    }
                    statusBadge
                    priorityBadge
                    if let type_ = detail.issueType {
                        Text(type_)
                            .font(.caption2).fontWeight(.medium)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                    }
                    Spacer()
                    if workingDirectory != nil {
                        Button {
                            openReply()
                        } label: {
                            Image(systemName: "text.append")
                        }
                        .buttonStyle(.borderless)
                        .help("Add a signed, dated note to \(detail.id)")
                        Button {
                            describingChanges = true
                            describeTakesFocus = true
                        } label: {
                            Image(systemName: "wand.and.stars")
                        }
                        .buttonStyle(.borderless)
                        .help("Describe changes to \(detail.id) in your own words; Claude proposes them for you to tick")
                    }
                    if let onEdit {
                        Button(action: onEdit) {
                            Image(systemName: "pencil")
                        }
                        .buttonStyle(.borderless)
                        .help("Edit \(detail.id)")
                    }
                }
                Text(detail.title)
                    .font(.headline)
                    .textSelection(.enabled)
            }

            // Metadata row
            if detail.owner != nil || detail.assignee != nil || !(detail.labels ?? []).isEmpty {
                HStack(spacing: 12) {
                    if let person = detail.assignee ?? detail.owner {
                        Label(person, systemImage: "person")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let labels = detail.labels, !labels.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "tag").font(.caption2)
                            Text(labels.joined(separator: ", ")).font(.caption)
                        }
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
            
            // Date metadata section
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 16) {
                    if let created = detail.createdAt {
                        HStack(spacing: 4) {
                            Text("Created:").foregroundStyle(.secondary)
                            Text(absoluteDate(from: created))
                        }
                        .font(.caption)
                    }
                    
                    HStack(spacing: 4) {
                        Text("Updated:").foregroundStyle(.secondary)
                        Text(relativeAge(from: detail.updatedAt))
                    }
                    .font(.caption)
                    
                    Spacer()
                }
                
                HStack(spacing: 16) {
                    if let started = detail.startedAt {
                        HStack(spacing: 4) {
                            Text("Started:").foregroundStyle(.secondary)
                            Text(absoluteDate(from: started))
                        }
                        .font(.caption)
                    }
                    
                    if let due = detail.due {
                        HStack(spacing: 4) {
                            Text("Due:").foregroundStyle(.secondary)
                            Text(absoluteDate(from: due))
                                .foregroundStyle(dueColor(from: due))
                        }
                        .font(.caption)
                    }
                    
                    if let deferUntil = detail.deferUntil {
                        HStack(spacing: 4) {
                            Text("Deferred:").foregroundStyle(.secondary)
                            Text(absoluteDate(from: deferUntil))
                        }
                        .font(.caption)
                    }
                    
                    Spacer()
                }
            }

            let items = reviewItems

            ForEach(looseDrafts(items)) { replyEditor($0) }

            if describingChanges, let dir = workingDirectory {
                FreeformUpdatePanel(detail: detail, workingDirectory: dir, initials: replyInitials(storedInitials),
                                    takesFocus: describeTakesFocus,
                                    onApplied: { onNotesAppended?() },
                                    onClose: { describingChanges = false; describeTakesFocus = false })
            }

            if needsYouMode {
                needsYouList(items)
            }

            // Description
            if let desc = detail.description, !desc.isEmpty {
                MarkdownSection(title: "Description", markdown: desc, findKey: findKey(detail.id, "Description"),
                                findTerm: findTerm, flagged: flagged("Description", in: items))
            }

            // Design notes
            if let design = detail.design, !design.isEmpty {
                MarkdownSection(title: "Design", markdown: design, findKey: findKey(detail.id, "Design"),
                                findTerm: findTerm, flagged: flagged("Design", in: items))
            }

            // Acceptance Criteria
            if let ac = detail.acceptanceCriteria, !ac.isEmpty {
                MarkdownSection(title: "Acceptance Criteria", markdown: ac, findKey: findKey(detail.id, "Acceptance Criteria"),
                                findTerm: findTerm, flagged: flagged("Acceptance Criteria", in: items))
            }

            // Notes
            if let notes = detail.notes, !notes.isEmpty {
                MarkdownSection(title: "Notes", markdown: notes, findKey: findKey(detail.id, "Notes"),
                                findTerm: findTerm, flagged: flagged("Notes", in: items))
            }

            // Parent
            let parent = detail.dependencies?.first(where: { $0.dependencyType == "parent-child" })
            if let parent {
                RelationSection(title: "Parent", items: [parent], symbol: "arrow.up")
            }

            // Blocks (things this issue blocks — in dependents)
            let blocks = detail.dependents?.filter { $0.dependencyType == "blocks" } ?? []
            if !blocks.isEmpty {
                RelationSection(title: "Blocks", items: blocks, symbol: "arrow.backward")
            }

            // Children (parent-child dependents)
            let children = detail.dependents?.filter { $0.dependencyType == "parent-child" } ?? []
            if !children.isEmpty {
                RelationSection(title: "Children", items: children, symbol: "arrow.down")
            }

            // Other dependencies (non-parent upstream)
            let otherDeps = detail.dependencies?.filter { $0.dependencyType != "parent-child" } ?? []
            if !otherDeps.isEmpty {
                RelationSection(title: "Dependencies", items: otherDeps, symbol: "link")
            }

            // Comments
            if let comments = detail.comments, !comments.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Comments")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    ForEach(comments) { comment in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(comment.author).font(.caption).fontWeight(.medium)
                                Spacer()
                                Text(comment.createdAt).font(.caption2).foregroundStyle(.secondary)
                            }
                            MarkdownBody(markdown: comment.text, findKey: findKey(detail.id, "comment-\(comment.id)"),
                                         findTerm: findTerm, flagged: flagged("Comments", in: items))
                        }
                        .padding(8)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
        }
        .textSelection(.enabled)
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            if let dir = workingDirectory, !DescribeDrafts.text(workspace: dir, issueID: detail.id).isEmpty {
                describingChanges = true
            }
        }
        .task(id: needsYouMode && usesAI ? ai.contentKey(for: detail) : "") {
            guard needsYouMode && usesAI else { return }
            ai.requestIfNeeded(detail, initials: replyInitials(storedInitials))
            ai.refreshIfChanged(detail, initials: replyInitials(storedInitials))
        }
    }

    /// The "Needs you" callout: questions and decisions found in the content, each with a reply.
    @ViewBuilder
    private func needsYouList(_ items: [ReviewItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            needsYouHeader(items)
            needsYouBrief(items)
            if usesAI { needsYouAIEntries(items) } else { needsYouRuleEntries(items) }
            needsYouFooter(items)
        }
        .padding(10)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.orange.opacity(0.35)))
    }

    // The "Needs you" callout is built from these pieces: one big body took the type-checker
    // ~9.5 s (bt-kch).

    /// Title row: item count, and the brief's model, timer and refresh button.
    @ViewBuilder
    private func needsYouHeader(_ items: [ReviewItem]) -> some View {
            HStack(spacing: 6) {
                Image(systemName: "person.fill.questionmark").foregroundStyle(.orange)
                Text(usesAI ? "Brief" : "Needs you").font(.caption).fontWeight(.semibold).textCase(.uppercase)
                if !items.isEmpty {
                    let open = items.filter { !isAnswered($0, notes: detail.notes) }.count
                    Text(open == items.count ? "\(open)" : "\(open) of \(items.count) unanswered")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if usesAI {
                    if ai.isLoading(detail) {
                        ProgressView().scaleEffect(0.5).frame(height: 12)
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let elapsed = context.date.timeIntervalSince(ai.loadingSince(detail) ?? context.date)
                            Text("Asking \(AnthropicReview.model) (\(AnthropicReview.effort))\u{2026} \(Int(elapsed)) s")
                                .font(.caption2).foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    } else {
                        // The settings the shown brief was made with, which may differ from the current ones.
                        Text(ai.brief(for: detail)?.timing.map { "\($0.model) (\($0.effort))" } ?? AnthropicReview.model)
                            .font(.caption2).foregroundStyle(.secondary)
                        Button {
                            ai.refresh(detail, initials: replyInitials(storedInitials))
                        } label: {
                            Image(systemName: "arrow.clockwise").font(.caption2)
                        }
                        .buttonStyle(.borderless)
                        .help("Make a new brief from the issue as it is now")
                    }
                } else {
                    Text("Built-in rules").font(.caption2).foregroundStyle(.secondary)
                }
            }
    }

    /// Brief errors, the stale notice and the brief's summary.
    @ViewBuilder
    private func needsYouBrief(_ items: [ReviewItem]) -> some View {
            if usesAI, let error = ai.error(for: detail) {
                Text(error.message).font(.caption).foregroundStyle(.red)
                if let url = error.recordURL { recordLink(url) }
            }
            if usesAI, ai.isStale(detail), !ai.isLoading(detail) {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                    Text("The issue has changed since this brief.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Refresh") { ai.refresh(detail, initials: replyInitials(storedInitials)) }
                        .buttonStyle(.link).font(.caption)
                }
            }
            if usesAI, let brief = ai.brief(for: detail) {
                BriefSummaryView(brief: brief)
                if !items.isEmpty { Divider() }
            }
    }

    /// The brief's open decisions, and the answered ones in a disclosure.
    @ViewBuilder
    private func needsYouAIEntries(_ items: [ReviewItem]) -> some View {
                // Claude also returns what it judged already answered, so an empty list explains itself.
                let open = items.filter { !isAnswered($0, notes: detail.notes) }
                let answered = items.filter { isAnswered($0, notes: detail.notes) }
                if open.isEmpty, ai.brief(for: detail) != nil {
                    Text(answered.isEmpty ? "Nothing is waiting on you." : "Nothing is waiting on you: everything is answered.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(open) { item in
                    let issueID = detail.id
                    DecisionItemView(item: item,
                                     answered: false,
                                     canReply: workingDirectory != nil,
                                     draft: Binding(get: { ai.draft(issueID, item.id) },
                                                    set: { ai.setDraft($0, issueID, item.id, workspace: workingDirectory ?? "") }),
                                     changes: optionChanges,
                                     onAsk: askAction(item))
                    quickChat(item)
                }
                if !answered.isEmpty {
                    DisclosureGroup(isExpanded: $showAnswered) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(answered) { item in
                                AnsweredItemRow(item: item)
                            }
                        }
                        .padding(.top, 4)
                    } label: {
                        Text("Answered (\(answered.count))").font(.caption).fontWeight(.medium)
                    }
                    .help("Items Claude judged already answered, with the answer it found")
                }
    }

    /// The built-in rules' items, each with a reply.
    @ViewBuilder
    private func needsYouRuleEntries(_ items: [ReviewItem]) -> some View {
                if items.isEmpty {
                    Text("Nothing is waiting on you.").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(items) { item in
                    let draft = replyDrafts.first { $0.item == item.id }
                    VStack(alignment: .leading, spacing: 6) {
                        ReviewItemRow(item: item,
                                      answered: isAnswered(item, notes: detail.notes),
                                      isReplying: draft != nil || workingDirectory == nil,
                                      onReply: { openReply(to: item) },
                                      onAsk: askAction(item))
                        quickChat(item).padding(.leading, 22)
                        if let draft {
                            replyEditor(draft).padding(.leading, 22)
                        }
                    }
                }
    }

    private func askAction(_ item: ReviewItem) -> (() -> Void)? {
        guard workingDirectory != nil else { return nil }
        return { askingAbout = askingAbout == item.id ? nil : item.id }
    }

    @ViewBuilder
    private func quickChat(_ item: ReviewItem) -> some View {
        if askingAbout == item.id, let dir = workingDirectory {
            QuickChatPanel(item: item, detail: detail, workingDirectory: dir, initials: replyInitials(storedInitials),
                           onClose: { askingAbout = nil })
        }
    }

    /// The Record button and the brief's timing line.
    @ViewBuilder
    private func needsYouFooter(_ items: [ReviewItem]) -> some View {
            if usesAI, workingDirectory != nil, !items.isEmpty {
                let drafted = draftedItems(items.filter { !isAnswered($0, notes: detail.notes) })
                let count = drafted.count
                let changeCount = chosenChanges(drafted).count
                HStack {
                    if let recordError {
                        Text(recordError).font(.caption).foregroundStyle(.red)
                    }
                    Spacer()
                    Button {
                        recordAnswers(items.filter { !isAnswered($0, notes: detail.notes) })
                    } label: {
                        if isRecording {
                            ProgressView().scaleEffect(0.6)
                        } else {
                            Text(recordLabel(answers: count, changes: changeCount))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isRecording || count == 0)
                    .help(changeCount == 0 ? "Append your answers to Notes in one update, each signed and dated"
                          : "Make the ticked changes, then append your answers to Notes, each signed and dated")
                }
            }
            if usesAI, let timing = ai.brief(for: detail)?.timing {
                HStack(spacing: 8) {
                    Label(timing.summary, systemImage: "stopwatch")
                        .font(.caption2).foregroundStyle(.tertiary)
                        .help(timing.detail)
                    if let url = timing.recordURL { recordLink(url) }
                }
            }
    }

    private func recordLabel(answers: Int, changes: Int) -> String {
        let record = answers <= 1 ? "Record answer" : "Record \(answers) answers"
        switch changes {
        case 0:  return record + " in Notes"
        case 1:  return record + " and make 1 change"
        default: return record + " and make \(changes) changes"
        }
    }

    /// Shows the saved request and response for a brief (a JSON file) in the Finder.
    private func recordLink(_ url: URL) -> some View {
        Button("Request & response") {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        .buttonStyle(.link)
        .font(.caption2)
        .help("Show this brief's saved request and response in the Finder: \(url.lastPathComponent)")
    }

    private var statusBadge: some View {
        let (symbol, color): (String, Color) = {
            switch detail.status {
            case "open":        return ("\u{25CB}", .primary)
            case "in_progress": return ("\u{25D0}", .blue)
            case "closed":      return ("\u{2713}", .green)
            case "deferred":    return ("\u{2744}", .purple)
            default:            return ("\u{25CF}", .orange)
            }
        }()
        return Text(symbol)
            .font(.caption)
            .foregroundStyle(color)
    }

    private var priorityBadge: some View {
        let color: Color = {
            switch detail.priority {
            case 0: return .red
            case 1: return .orange
            case 2: return .blue
            case 3: return .teal
            default: return .secondary
            }
        }()
        return Text("P\(detail.priority)")
            .font(.caption2).fontWeight(.semibold)
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color, in: Capsule())
    }
}

struct MarkdownBody: View {
    let markdown: String
    var findKey: String = ""
    var findTerm: String = ""
    var flagged: [String] = []
    @State private var renderedHeight: CGFloat? = nil   // nil until the page is measured
    var body: some View {
        MarkdownWebView(markdown: markdown, findKey: findKey, findTerm: findTerm, flagged: flagged, height: $renderedHeight)
            .frame(height: renderedHeight ?? estimatedMarkdownHeight(markdown, width: MarkdownWebView.lastWidth))
    }
}

struct MarkdownSection: View {
    let title: String
    let markdown: String
    var findKey: String = ""       // this section's place in Find in details; "" = not searched
    var findTerm: String = ""
    var flagged: [String] = []
    @State private var renderedHeight: CGFloat? = nil   // nil until the page is measured

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            MarkdownWebView(markdown: markdown, findKey: findKey, findTerm: findTerm, flagged: flagged, height: $renderedHeight)
                .frame(height: renderedHeight ?? estimatedMarkdownHeight(markdown, width: MarkdownWebView.lastWidth))
        }
    }
}

// MARK: - Markdown Web Renderer

/// WKWebView subclass that forwards scroll events to the parent ScrollView
/// instead of consuming them, so the SwiftUI ScrollView stays in control.
class NonScrollingWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }
}

struct MarkdownWebView: NSViewRepresentable {
    let markdown: String
    var findKey: String = ""       // identifies this view to the find navigator
    var findTerm: String = ""      // highlighted with <mark> wherever it occurs
    var flagged: [String] = []     // quotes whose blocks are highlighted as "Needs you"
    @Binding var height: CGFloat?
    /// Width of the last page measured: near enough for estimating the next one's height.
    static var lastWidth: CGFloat = 370
    @Environment(\.findNavigator) private var findNavigator

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }

    func makeNSView(context: Context) -> NonScrollingWebView {
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = true
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences = prefs
        // Reports the page's size when it changes, so the section follows the panel's width. In
        // its own content world, out of reach of anything in the page.
        config.userContentController.addUserScript(WKUserScript(
            source: """
            new ResizeObserver(function () {
              var box = document.documentElement.getBoundingClientRect();
              window.webkit.messageHandlers.btSize.postMessage([box.width, Math.ceil(box.height)]);
            }).observe(document.documentElement);
            """,
            injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        config.userContentController.add(PageSizeHandler(context.coordinator), contentWorld: .defaultClient, name: "btSize")
        let webView = NonScrollingWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        return webView
    }

    func updateNSView(_ webView: NonScrollingWebView, context: Context) {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let c = context.coordinator
        c.webView = webView
        if c.findKey != findKey || c.navigator !== findNavigator {
            c.findKey = findKey
            c.navigator = findNavigator
            if !findKey.isEmpty { findNavigator?.register(c, key: findKey) }
        }
        c.findTerm = findTerm
        c.flagged = flagged
        // Reload only when the content changes; highlight changes are applied in place, so
        // typing in the find field doesn't re-render (and re-measure) every section.
        if c.loadedMarkdown != markdown || c.loadedDark != isDark {
            c.loadedMarkdown = markdown
            c.loadedDark = isDark
            c.isLoaded = false
            webView.loadHTMLString(markdownHTML(markdown, dark: isDark), baseURL: nil)
        } else if c.isLoaded {
            c.applyHighlights(webView)
        }
    }

    /// Passes size reports on to the coordinator, which WebKit would otherwise keep alive.
    private class PageSizeHandler: NSObject, WKScriptMessageHandler {
        weak var coordinator: Coordinator?
        init(_ coordinator: Coordinator) { self.coordinator = coordinator }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let size = message.body as? [Double], size.count == 2 else { return }
            coordinator?.pageResized(width: size[0], height: size[1])
        }
    }

    class Coordinator: NSObject, WKNavigationDelegate {
        @Binding var height: CGFloat?
        var loadedMarkdown: String? = nil
        var loadedDark = false
        var isLoaded = false
        var findKey = ""
        weak var navigator: FindNavigator?
        weak var webView: WKWebView?
        private var matchBox: NSRect? = nil   // the current match, in the web view's coordinates
        var findTerm = ""
        var flagged: [String] = []
        private var applied: (String, [String])? = nil
        init(height: Binding<CGFloat?>) { _height = height }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoaded = true
            applied = nil
            applyHighlights(webView)
            // Not scrollHeight: that is never less than the view's own height, so a section that
            // started too tall, or whose text got shorter, would keep a gap below it.
            webView.evaluateJavaScript("Math.ceil(document.documentElement.getBoundingClientRect().height)") { result, _ in
                if let h = result as? CGFloat {
                    DispatchQueue.main.async {
                        if webView.frame.width > 0 { MarkdownWebView.lastWidth = webView.frame.width }
                        self.height = max(20, h)
                    }
                }
            }
        }

        /// The text has rewrapped, usually because the panel's width changed (bt-jma). Reports from
        /// before the page has finished loading are left to didFinish, and a view being moved
        /// between windows can briefly have no width.
        func pageResized(width: CGFloat, height newHeight: CGFloat) {
            guard isLoaded, width > 0 else { return }
            MarkdownWebView.lastWidth = width
            let newHeight = max(20, newHeight)
            if height != newHeight { height = newHeight }
        }

        /// Highlights don't change the layout, so the measured height stays valid.
        func applyHighlights(_ webView: WKWebView) {
            if let applied, applied.0 == findTerm, applied.1 == flagged { return }
            if applied == nil && findTerm.isEmpty && flagged.isEmpty { applied = ("", []); return }
            applied = (findTerm, flagged)
            guard let data = try? JSONSerialization.data(withJSONObject: [findTerm, flagged]),
                  let args = String(data: data, encoding: .utf8) else { return }
            let term = findTerm, key = findKey
            webView.evaluateJavaScript("btHighlight.apply(null, \(args))") { [weak navigator] result, _ in
                guard let count = result as? Int else { return }
                navigator?.didMark(count, term: term, key: key)
            }
        }

        /// Marks the `index`th match as the current one (nil: none) and scrolls the panel to it.
        func selectMatch(_ index: Int?, reveal: Bool = true) {
            matchBox = nil
            guard let webView else { return }
            webView.evaluateJavaScript("btSelect(\(index ?? -1))") { [weak self, weak webView] result, _ in
                // The user may have started scrolling since this was asked for.
                guard reveal, self?.navigator?.isRevealing == true,
                      let webView, let box = result as? [Double], box.count == 4 else { return }
                // The page doesn't scroll itself, so its coordinates are the web view's (which is
                // flipped, like the page). A margin keeps the match off the panel's edge.
                let match = NSRect(x: box[0], y: box[1], width: box[2], height: box[3])
                self?.matchBox = match
                webView.scrollToVisible(match.insetBy(dx: 0, dy: -60))
            }
        }

        /// Whether the match last marked by selectMatch is inside the panel's visible part.
        var matchIsVisible: Bool {
            guard let webView, let matchBox, let panel = webView.enclosingScrollView?.documentView else { return false }
            let visible = panel.visibleRect, box = panel.convert(matchBox, from: webView)
            return box.minY >= visible.minY && box.maxY <= visible.maxY
        }
    }
}

/// Rough height of rendered Markdown, used until its page has loaded and been measured. The
/// detail panel's LazyVStack loses its scroll position when cards above the visible part grow a
/// lot, so a section must start near its final height (bt-1gj). The numbers follow markdownHTML's
/// styles; convertMarkdownToHTML makes each source line its own block.
func estimatedMarkdownHeight(_ markdown: String, width: CGFloat) -> CGFloat {
    let lineHeight: CGFloat = 20
    func textLines(_ count: Int, charWidth: CGFloat, indent: CGFloat = 0) -> CGFloat {
        max(1, (CGFloat(count) * charWidth / max(60, width - indent)).rounded(.up))
    }
    var height: CGFloat = 0
    var inCode = false
    // A link shows only its text.
    let shown = markdown.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
    for line in shown.components(separatedBy: "\n") {
        if line.hasPrefix("```") {
            inCode.toggle()
            if inCode { height += 33 }   // the block's padding, border and margins
        } else if inCode {
            height += textLines(line.count, charWidth: 6.7, indent: 26) * lineHeight
        } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
            continue   // its margins collapse into its neighbours'
        } else if line.hasPrefix("#") {
            height += textLines(line.count, charWidth: 7.5) * 22 + 13
        } else if line.hasPrefix("- ") || line.hasPrefix("* ")
                    || line.range(of: #"^\d+\. "#, options: .regularExpression) != nil {
            height += textLines(line.count, charWidth: 6.6, indent: 18) * lineHeight + 2
        } else {
            height += textLines(line.count, charWidth: 6.6) * lineHeight + 6.5
        }
    }
    return max(lineHeight, height)
}

// MARK: - Markdown → HTML

private func markdownHTML(_ md: String, dark: Bool) -> String {
    """
<!DOCTYPE html>
<html>
<head>
<meta charset="UTF-8">
<style>
* { box-sizing: border-box; margin: 0; padding: 0; }
body {
  font-family: -apple-system, BlinkMacSystemFont, 'Helvetica Neue', sans-serif;
  font-size: 13px;
  line-height: 1.55;
  color: \(dark ? "#ddd" : "#222");
  background: transparent;
  padding: 0;
  word-wrap: break-word;
}
p { margin: 0.5em 0; }
h1 { font-size: 1.3em; font-weight: 700; margin: 0.8em 0 0.3em; }
h2 { font-size: 1.1em; font-weight: 600; margin: 0.8em 0 0.3em; }
h3 { font-size: 1.0em; font-weight: 600; margin: 0.6em 0 0.2em; color: \(dark ? "#aaa" : "#555"); }
ul, ol { padding-left: 1.4em; margin: 0.4em 0; }
li { margin: 0.15em 0; }
code {
  font-family: 'SF Mono', Menlo, Monaco, Consolas, monospace;
  font-size: 0.88em;
  background: \(dark ? "#2d2d2d" : "#f0f0f0");
  padding: 0.1em 0.3em;
  border-radius: 3px;
}
pre {
  background: \(dark ? "#1e1e1e" : "#f5f5f5");
  border: 1px solid \(dark ? "#3a3a3a" : "#e0e0e0");
  border-radius: 5px;
  padding: 0.7em 0.9em;
  margin: 0.5em 0;
  overflow-x: auto;
  white-space: pre-wrap;
  word-break: break-all;
}
pre code {
  background: none;
  padding: 0;
  border-radius: 0;
  font-size: 0.85em;
  color: \(dark ? "#ccc" : "#333");
}
blockquote {
  border-left: 3px solid \(dark ? "#555" : "#ccc");
  padding-left: 0.8em;
  color: \(dark ? "#999" : "#666");
  margin: 0.4em 0;
}
strong { font-weight: 600; }
em { font-style: italic; }
a { color: \(dark ? "#7ab3f5" : "#0066cc"); text-decoration: none; }
mark.bt-find { background: #ffd54f; color: #000; border-radius: 2px; }
mark.bt-current { background: #ff9500; }
.bt-flag { background: \(dark ? "rgba(255,159,10,0.22)" : "rgba(255,149,0,0.16)"); box-shadow: -4px 0 0 #ff9500; border-radius: 2px; }
</style>
<script>\(markdownHighlightScript)</script>
</head>
<body>\(convertMarkdownToHTML(md))</body>
</html>
"""
}

/// `btHighlight(term, quotes)`: marks every case-insensitive occurrence of `term`, and flags
/// each block whose text contains one of `quotes` (compared without markdown markers, case or
/// extra whitespace, since the quotes come from the markdown source or from Claude). Returns the
/// number of occurrences marked. `btSelect(i)` marks the `i`th one as current and returns its box.
private let markdownHighlightScript = #"""
function btNorm(s) { return s.toLowerCase().replace(/[*_`]/g, '').replace(/\s+/g, ' ').trim(); }
function btHighlight(term, quotes) {
  document.querySelectorAll('mark.bt-find').forEach(function (m) { m.replaceWith(document.createTextNode(m.textContent)); });
  document.body.normalize();
  document.querySelectorAll('.bt-flag').forEach(function (e) { e.classList.remove('bt-flag'); });
  var qs = quotes.map(btNorm).filter(function (q) { return q.length > 0; });
  if (qs.length) {
    document.querySelectorAll('p, li, blockquote, h1, h2, h3, pre').forEach(function (el) {
      var t = btNorm(el.textContent);
      if (!t) return;
      if (qs.some(function (q) {
        return t.indexOf(q) >= 0 || (q.length > 40 && t.indexOf(q.slice(0, 40)) >= 0) || (t.length > 20 && q.indexOf(t) >= 0);
      })) el.classList.add('bt-flag');
    });
  }
  if (!term) return 0;
  var lt = term.toLowerCase(), n = 0, nodes = [];
  var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  while (walker.nextNode()) nodes.push(walker.currentNode);
  nodes.forEach(function (node) {
    var text = node.nodeValue, lower = text.toLowerCase(), i = lower.indexOf(lt);
    if (i < 0) return;
    var frag = document.createDocumentFragment(), last = 0;
    while (i >= 0) {
      frag.appendChild(document.createTextNode(text.slice(last, i)));
      var m = document.createElement('mark');
      m.className = 'bt-find';
      m.textContent = text.slice(i, i + lt.length);
      frag.appendChild(m);
      n++;
      last = i + lt.length;
      i = lower.indexOf(lt, last);
    }
    frag.appendChild(document.createTextNode(text.slice(last)));
    node.parentNode.replaceChild(frag, node);
  });
  return n;
}
function btSelect(index) {
  document.querySelectorAll('mark.bt-current').forEach(function (m) { m.classList.remove('bt-current'); });
  var m = document.querySelectorAll('mark.bt-find')[index];
  if (!m) return null;
  m.classList.add('bt-current');
  var r = m.getBoundingClientRect();
  return [r.left, r.top, r.width, r.height];
}
"""#

private func convertMarkdownToHTML(_ md: String) -> String {
    var html = ""
    let lines = md.components(separatedBy: "\n")
    var i = 0
    var inUL = false
    var inOL = false

    func closeLists() {
        if inUL { html += "</ul>\n"; inUL = false }
        if inOL { html += "</ol>\n"; inOL = false }
    }

    while i < lines.count {
        let raw = lines[i]
        let line = raw

        // Fenced code block
        if line.hasPrefix("```") {
            closeLists()
            let lang = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            var codeLines: [String] = []
            i += 1
            while i < lines.count && !lines[i].hasPrefix("```") {
                codeLines.append(lines[i])
                i += 1
            }
            let escaped = codeLines.joined(separator: "\n")
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            html += "<pre><code class=\"language-\(htmlEscape(lang))\">\(escaped)</code></pre>\n"
            i += 1
            continue
        }

        // ATX headings
        if line.hasPrefix("### ") {
            closeLists()
            html += "<h3>\(inlineMarkdown(String(line.dropFirst(4))))</h3>\n"
        } else if line.hasPrefix("## ") {
            closeLists()
            html += "<h2>\(inlineMarkdown(String(line.dropFirst(3))))</h2>\n"
        } else if line.hasPrefix("# ") {
            closeLists()
            html += "<h1>\(inlineMarkdown(String(line.dropFirst(2))))</h1>\n"
        }
        // Unordered list
        else if line.hasPrefix("- ") || line.hasPrefix("* ") {
            if inOL { html += "</ol>\n"; inOL = false }
            if !inUL { html += "<ul>\n"; inUL = true }
            let content = line.hasPrefix("- ") ? String(line.dropFirst(2)) : String(line.dropFirst(2))
            html += "<li>\(inlineMarkdown(content))</li>\n"
        }
        // Ordered list
        else if let match = line.range(of: #"^\d+\. "#, options: .regularExpression) {
            if inUL { html += "</ul>\n"; inUL = false }
            if !inOL { html += "<ol>\n"; inOL = true }
            let content = String(line[match.upperBound...])
            html += "<li>\(inlineMarkdown(content))</li>\n"
        }
        // Blockquote
        else if line.hasPrefix("> ") {
            closeLists()
            html += "<blockquote>\(inlineMarkdown(String(line.dropFirst(2))))</blockquote>\n"
        }
        // Blank line
        else if line.trimmingCharacters(in: .whitespaces).isEmpty {
            closeLists()
            html += "<p></p>\n"
        }
        // Regular paragraph line
        else {
            closeLists()
            html += "<p>\(inlineMarkdown(line))</p>\n"
        }

        i += 1
    }
    closeLists()
    return html
}

/// Convert inline markdown within a single line (bold, italic, inline code, links).
private func inlineMarkdown(_ text: String) -> String {
    var s = htmlEscape(text)
    // Inline code (must come before bold/italic to avoid double-processing)
    s = applyPattern(s, pattern: "`([^`]+)`", template: "<code>$1</code>")
    // Bold+italic
    s = applyPattern(s, pattern: "\\*\\*\\*(.+?)\\*\\*\\*", template: "<strong><em>$1</em></strong>")
    // Bold
    s = applyPattern(s, pattern: "\\*\\*(.+?)\\*\\*", template: "<strong>$1</strong>")
    s = applyPattern(s, pattern: "__(.+?)__", template: "<strong>$1</strong>")
    // Italic
    s = applyPattern(s, pattern: "\\*([^*]+)\\*", template: "<em>$1</em>")
    s = applyPattern(s, pattern: "(?<![\\w])_([^_]+)_(?![\\w])", template: "<em>$1</em>")
    // Links
    s = applyPattern(s, pattern: "\\[([^\\]]+)\\]\\(([^)]+)\\)", template: "<a href=\"$2\">$1</a>")
    return s
}

private func htmlEscape(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;")
     .replacingOccurrences(of: "<", with: "&lt;")
     .replacingOccurrences(of: ">", with: "&gt;")
     .replacingOccurrences(of: "\"", with: "&quot;")
}

private func applyPattern(_ input: String, pattern: String, template: String) -> String {
    guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return input }
    let range = NSRange(input.startIndex..., in: input)
    return re.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: template)
}

struct RelationSection: View {
    let title: String
    let items: [BeadsDependency]
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            ForEach(items) { item in
                HStack(spacing: 6) {
                    Image(systemName: symbol).font(.caption2).foregroundStyle(.secondary)
                    Text(item.id)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text(item.title)
                        .font(.callout)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Spacer()
                    Text("P\(item.priority)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Issue Row

struct IssueRow: View {
    let issue: BeadsIssue
    @Binding var copiedID: String?
    var showDetailPanel: Bool = false
    var onEdit: () -> Void = {}
    var onShowDetail: () -> Void = {}
    var onClaim: () -> Void = {}
    var onClose: () -> Void = {}
    var onCopyDetails: () -> Void = {}

    var body: some View {
        HStack(spacing: 10) {
            Text(issue.statusSymbol)
                .foregroundStyle(issue.statusColor)
                .frame(width: 16)

            Text(issue.id)
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(minWidth: 120, alignment: .leading)

            priorityBadge(issue.priorityLabel)

            if issue.dependencyCount + issue.dependentCount > 0 {
                Image(systemName: "link")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help("\(issue.dependencyCount) dependenc\(issue.dependencyCount == 1 ? "y" : "ies"), \(issue.dependentCount) dependent\(issue.dependentCount == 1 ? "" : "s")")
            }

            Text(issue.title).lineLimit(1)

            Spacer()

            if copiedID == issue.id {
                Text("Copied!").font(.caption).foregroundStyle(.green)
            }

            // Due badge — only shown when a due date is set
            if let due = issue.due {
                Text(shortDate(from: due))
                    .font(.caption2).fontWeight(.medium)
                    .foregroundStyle(dueColor(from: due))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(dueColor(from: due).opacity(0.15), in: Capsule())
            }

            // Age label (relative time since last update)
            Text(relativeAge(from: issue.updatedAt))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .opacity(issue.isContext ? 0.45 : 1)
        .contentShape(Rectangle())
        // With the detail panel shown, the row has no tap gestures so the List's own selection
        // (click, ⌘-click, Shift-click, drag) works; double-click edits via the List's
        // primaryAction. A tap gesture here swallows those clicks. With the panel hidden,
        // clicking copies the ID and double-clicking edits.
        .gesture(TapGesture(count: 2).onEnded { onEdit() }, including: showDetailPanel ? .subviews : .all)
        .gesture(TapGesture().onEnded { copyID() }, including: showDetailPanel ? .subviews : .all)
        .contextMenu {
            Button("Edit\u{2026}") { onEdit() }
            Button("View Detail") { onShowDetail() }
            Divider()
            Button("Copy ID") { copyID() }
            Button("Copy Title") { copyTitle() }
            Button("Copy Details as Markdown") { onCopyDetails() }
            Divider()
            Menu("Status") {
                Button("Claim") { onClaim() }
                Divider()
                Button("Close") { onClose() }
            }
        }
        .help((issue.isContext ? "Doesn\u{2019}t match the filters or search; shown because an issue under it does\n" : "")
            + (showDetailPanel
                ? "Click to select \u{00B7} Double-click to edit"
                : "Click to copy ID \u{00B7} Double-click to edit"))
        .padding(.vertical, 2)
    }

    private func priorityBadge(_ p: String) -> some View {
        let color: Color = {
            switch p {
            case "P0": return .red
            case "P1": return .orange
            case "P2": return .blue
            case "P3": return .teal
            default:   return .secondary
            }
        }()
        return Text(p)
            .font(.caption2).fontWeight(.semibold)
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color, in: Capsule())
    }

    private func copyID() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(issue.id, forType: .string)
        withAnimation { copiedID = issue.id }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if copiedID == issue.id { withAnimation { copiedID = nil } }
        }
    }

    private func copyTitle() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(issue.title, forType: .string)
    }
}

// MARK: - Issue Detail Sheet

struct IssueDetailSheet: View {
    let issue: BeadsIssue
    let workingDirectory: String

    @Environment(\.dismiss) private var dismiss
    @State private var output    = ""
    @State private var isLoading = true
    @State private var error: String? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(issue.id)
                    .font(.system(.headline, design: .monospaced))
                Text("\u{2013}")
                Text(issue.title)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                Spacer()
                Button("Close") { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.escape, modifiers: [])
            }
            .padding()
            .background(.bar)
            Divider()
            if isLoading {
                ProgressView("Loading\u{2026}")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = error {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 32)).foregroundStyle(.orange)
                    Text(err).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
                }
                .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    Text(output)
                        .font(.system(.body, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding()
                }
            }
        }
        .frame(minWidth: 560, minHeight: 440)
        .task { await loadDetail() }
    }

    private func loadDetail() async {
        let dir = workingDirectory
        let id  = issue.id
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try BeadsRunner.show(id: id, workingDirectory: dir)
            }.value
            output = result
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }
}

// MARK: - Issue Edit Sheet

struct IssueEditSheet: View {
    let issue: BeadsIssue
    let workingDirectory: String
    let preferredWidth: CGFloat
    let preferredHeight: CGFloat
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var fields         = IssueFormFields()
    @State private var originalFields = IssueFormFields()   // snapshot at load time
    @State private var isLoading = true
    @State private var isSaving  = false
    @State private var error: String? = nil
    @State private var comments: [BeadsComment] = []
    @State private var dependencies: [BeadsDependency] = []
    @State private var dependents:   [BeadsDependency] = []
    @State private var newCommentText: String = ""
    @State private var isAddingComment = false
    @State private var commentError: String? = nil
    @State private var showDraftCommentAlert = false
    @State private var newDepID: String = ""
    @State private var newDepType: String = "blocks"
    @State private var isAddingDep = false
    @State private var depError: String? = nil
    @State private var dueDate: Date? = nil
    @State private var deferDate: Date? = nil
    @State private var originalDue: String? = nil
    @State private var originalDefer: String? = nil
    @State private var availableTypes: [String] = []

    private var canSave: Bool {
        !fields.title.trimmingCharacters(in: .whitespaces).isEmpty && !isSaving
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text(issue.id)
                    .font(.system(.headline, design: .monospaced))
                Text("\u{2013}")
                Text(issue.title)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                Spacer()
            }
            .padding()
            .background(.bar)
            Divider()

            if isLoading {
                ProgressView("Loading\u{2026}")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = error {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 32)).foregroundStyle(.orange)
                    Text(err).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
                    Button("Dismiss") { dismiss() }.buttonStyle(.bordered)
                }
                .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        IssueFormContent(fields: $fields, showDependencies: false, showNotes: false,
                                         availableTypes: availableTypes).padding()

                        Divider()
                        
                        // Date pickers section
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Dates").font(.subheadline).fontWeight(.medium)
                            
                            // Due date picker
                            HStack {
                                Text("Due").frame(width: 100, alignment: .trailing)
                                if let due = dueDate {
                                    DatePicker("", selection: Binding(
                                        get: { due },
                                        set: { dueDate = $0 }
                                    ), displayedComponents: .date)
                                    .labelsHidden()
                                    Button {
                                        dueDate = nil
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Clear due date")
                                } else {
                                    Button("Set due date") {
                                        dueDate = Date()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                                Spacer()
                            }
                            
                            // Defer date picker
                            HStack {
                                Text("Defer").frame(width: 100, alignment: .trailing)
                                if let defer_ = deferDate {
                                    DatePicker("", selection: Binding(
                                        get: { defer_ },
                                        set: { deferDate = $0 }
                                    ), displayedComponents: .date)
                                    .labelsHidden()
                                    Button {
                                        deferDate = nil
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Clear defer date")
                                } else {
                                    Button("Set defer date") {
                                        deferDate = Date()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                                Spacer()
                            }
                        }
                        .padding(.horizontal).padding(.vertical, 8)

                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            // Children subsection (parent-child dependents, read-only)
                            let children = dependents.filter { $0.dependencyType == "parent-child" }
                            if !children.isEmpty {
                                Text("Children").font(.subheadline).fontWeight(.medium)
                                ForEach(children) { child in
                                    HStack(spacing: 6) {
                                        Text(child.status == "closed" ? "\u{2713}" : child.status == "in_progress" ? "\u{25D0}" : "\u{25CB}")
                                            .font(.caption)
                                            .foregroundStyle(child.status == "closed" ? Color.green : child.status == "in_progress" ? Color.blue : Color.primary)
                                        Text(child.id)
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                        Text(child.title).font(.subheadline).lineLimit(1)
                                        Spacer()
                                        Text("P\(child.priority)").font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                Divider().padding(.vertical, 4)
                            }

                            Text("Dependencies").font(.subheadline).fontWeight(.medium)

                            if dependencies.isEmpty {
                                Text("No dependencies.").foregroundStyle(.secondary).font(.subheadline)
                            } else {
                                ForEach(dependencies) { dep in
                                    HStack(spacing: 6) {
                                        Text(dep.dependencyType ?? "depends-on")
                                            .font(.caption2).fontWeight(.semibold)
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 6).padding(.vertical, 2)
                                            .background(Color.teal, in: Capsule())
                                        Text(dep.id)
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                        Text(dep.title).font(.subheadline).lineLimit(1)
                                        Spacer()
                                        Text("P\(dep.priority)").font(.caption2).foregroundStyle(.secondary)
                                        Button { Task { await removeDep(dep) } } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                        .help("Remove this dependency")
                                    }
                                }
                            }

                            if let err = depError {
                                Text(err).foregroundStyle(.red).font(.caption).textSelection(.enabled)
                            }

                            HStack(spacing: 6) {
                                TextField("Issue ID", text: $newDepID)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 140)
                                Picker("", selection: $newDepType) {
                                    Text("blocks").tag("blocks")
                                    Text("tracks").tag("tracks")
                                    Text("related").tag("related")
                                    Text("parent-child").tag("parent-child")
                                    Text("discovered-from").tag("discovered-from")
                                }
                                .pickerStyle(.menu)
                                .frame(width: 160)
                                Button(isAddingDep ? "Adding\u{2026}" : "Add") {
                                    Task { await addDep() }
                                }
                                .buttonStyle(.bordered)
                                .disabled(newDepID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isAddingDep)
                            }
                        }
                        .padding(.horizontal).padding(.top, 8)

                        Divider()
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Notes").font(.subheadline).fontWeight(.medium)
                            formTextArea($fields.notes, placeholder: "Add notes\u{2026}", height: 80)
                            Text("Notes are saved along with other fields when you click Save.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal).padding(.top, 8)

                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Comments").font(.subheadline).fontWeight(.medium)

                            if comments.isEmpty {
                                Text("No comments yet.").foregroundStyle(.secondary).font(.subheadline)
                            } else {
                                ForEach(comments) { comment in
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack {
                                            Text(comment.author).fontWeight(.medium).font(.subheadline)
                                            Spacer()
                                            Text(comment.createdAt).font(.caption).foregroundStyle(.secondary)
                                        }
                                        MarkdownBody(markdown: comment.text)
                                    }
                                    .padding(8)
                                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                                }
                            }

                            if let err = commentError {
                                Text(err).foregroundStyle(.red).font(.caption).textSelection(.enabled)
                            }
                            HStack(alignment: .bottom, spacing: 8) {
                                formTextArea($newCommentText, placeholder: "Add a comment\u{2026}", height: 60)
                                Button(isAddingComment ? "Adding\u{2026}" : "Add") {
                                    Task { await addComment() }
                                }
                                .buttonStyle(.bordered)
                                .disabled(newCommentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isAddingComment)
                            }
                        }
                        .padding(.horizontal).padding(.vertical, 8)
                    }
                }
            }

            Divider()

            // Bottom bar
            HStack {
                Spacer()
                if isSaving { ProgressView().scaleEffect(0.75).padding(.trailing, 4) }
                Button("Cancel") { dismiss() }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.escape, modifiers: [])
                Button("Save") { attemptSave() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
                    .keyboardShortcut(.return, modifiers: .command)
            }
            .padding()
            .background(.bar)
        }
        .frame(width: max(520, preferredWidth - 80), height: max(540, preferredHeight - 100))
        .task { await loadDetail() }
        .task {
            let dir = workingDirectory
            availableTypes = await Task.detached { BeadsRunner.availableTypes(workingDirectory: dir) }.value
        }
        .alert("Unsaved Comment", isPresented: $showDraftCommentAlert) {
            Button("Add Comment & Save") {
                Task {
                    await addComment()
                    saveIssue()
                }
            }
            Button("Discard Comment & Save", role: .destructive) {
                newCommentText = ""
                saveIssue()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("You have an unsaved comment draft that hasn't been added yet. What would you like to do?")
        }
    }

    private func attemptSave() {
        let draft = newCommentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !draft.isEmpty {
            showDraftCommentAlert = true
        } else {
            saveIssue()
        }
    }

    private func loadDetail() async {
        let dir = workingDirectory
        let id  = issue.id
        do {
            let detail = try await Task.detached(priority: .userInitiated) {
                try BeadsRunner.showDetail(id: id, workingDirectory: dir)
            }.value
            fields = IssueFormFields.from(detail)
            originalFields = fields
            comments = detail.comments ?? []
            dependencies = detail.dependencies ?? []
            dependents   = detail.dependents   ?? []
            
            // Parse date strings into Date objects for pickers
            originalDue = detail.due
            originalDefer = detail.deferUntil
            if let dueStr = detail.due {
                dueDate = parseISO8601Date(dueStr)
            }
            if let deferStr = detail.deferUntil {
                deferDate = parseISO8601Date(deferStr)
            }
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    private func addComment() async {
        let text = newCommentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        isAddingComment = true
        commentError = nil
        let dir = workingDirectory
        let id = issue.id
        do {
            try await Task.detached(priority: .userInitiated) {
                try BeadsRunner.addComment(id: id, text: text, workingDirectory: dir)
            }.value
            let detail = try await Task.detached(priority: .userInitiated) {
                try BeadsRunner.showDetail(id: id, workingDirectory: dir)
            }.value
            comments = detail.comments ?? []
            newCommentText = ""
        } catch {
            commentError = error.localizedDescription
        }
        isAddingComment = false
    }

    private func addDep() async {
        let depID = newDepID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !depID.isEmpty else { return }
        isAddingDep = true
        depError = nil
        let dir = workingDirectory
        let id = issue.id
        let dtype = newDepType
        do {
            try await Task.detached(priority: .userInitiated) {
                try BeadsRunner.addDependency(issueID: id, depID: depID, type: dtype, workingDirectory: dir)
            }.value
            let detail = try await Task.detached(priority: .userInitiated) {
                try BeadsRunner.showDetail(id: id, workingDirectory: dir)
            }.value
            dependencies = detail.dependencies ?? []
            dependents   = detail.dependents   ?? []
            newDepID = ""
        } catch {
            depError = error.localizedDescription
        }
        isAddingDep = false
    }

    private func removeDep(_ dep: BeadsDependency) async {
        depError = nil
        let dir = workingDirectory
        let id = issue.id
        let depID = dep.id
        do {
            try await Task.detached(priority: .userInitiated) {
                try BeadsRunner.removeDependency(issueID: id, depID: depID, workingDirectory: dir)
            }.value
            let detail = try await Task.detached(priority: .userInitiated) {
                try BeadsRunner.showDetail(id: id, workingDirectory: dir)
            }.value
            dependencies = detail.dependencies ?? []
            dependents   = detail.dependents   ?? []
        } catch {
            depError = error.localizedDescription
        }
    }

    private func saveIssue() {
        guard canSave else { return }
        isSaving = true
        let snap     = fields
        let origSnap = originalFields
        let dir      = workingDirectory
        let id       = issue.id
        let snapDue = dueDate
        let snapDefer = deferDate
        let origDue = originalDue
        let origDefer = originalDefer
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try BeadsRunner.update(id: id, fields: snap, original: origSnap, workingDirectory: dir)
                
                // Handle due date changes
                let dueDateFormatter = ISO8601DateFormatter()
                dueDateFormatter.formatOptions = [.withInternetDateTime]
                
                if let newDue = snapDue {
                    let dueStr = dueDateFormatter.string(from: newDue)
                    if origDue != dueStr {
                        try BeadsRunner.setDue(id: id, due: dueStr, workingDirectory: dir)
                    }
                } else if origDue != nil {
                    // Clear due date if it was set but now is nil
                    try BeadsRunner.setDue(id: id, due: "", workingDirectory: dir)
                }
                
                // Handle defer date changes
                if let newDefer = snapDefer {
                    let deferStr = dueDateFormatter.string(from: newDefer)
                    if origDefer != deferStr {
                        try BeadsRunner.setDefer(id: id, deferUntil: deferStr, workingDirectory: dir)
                    }
                } else if origDefer != nil {
                    // Clear defer date if it was set but now is nil
                    try BeadsRunner.setDefer(id: id, deferUntil: "", workingDirectory: dir)
                }
                
                DispatchQueue.main.async {
                    isSaving = false
                    onSaved()
                    dismiss()
                }
            } catch {
                DispatchQueue.main.async {
                    isSaving = false
                    self.error = error.localizedDescription
                }
            }
        }
    }
}
