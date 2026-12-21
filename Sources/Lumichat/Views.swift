import SwiftUI
import AppKit
#if canImport(LumichatCore)
import LumichatCore
#endif

private struct ChatScrollMetrics: Equatable {
    var top: CGFloat = 0
    var height: CGFloat = 0
}

private struct ChatScrollMetricsKey: PreferenceKey {
    static var defaultValue: ChatScrollMetrics = ChatScrollMetrics()
    static func reduce(value: inout ChatScrollMetrics, nextValue: () -> ChatScrollMetrics) {
        value = nextValue()
    }
}

enum LumichatTheme {
    static let indigo = Color(red: 0.30, green: 0.27, blue: 0.78)
    static let violet = Color(red: 0.50, green: 0.36, blue: 0.86)
    static var gradient: LinearGradient {
        LinearGradient(colors: [indigo, violet], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct ContentView: View {
    @Environment(ChatViewModel.self) private var viewModel

    private var searchBinding: Binding<String> {
        Binding(get: { viewModel.searchText }, set: { viewModel.searchText = $0 })
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            if let conversation = viewModel.selectedConversation {
                ChatView(conversation: conversation)
                    .id(conversation.id)
            } else {
                ContentUnavailableView {
                    Label("Žádná konverzace", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("Vytvoř novou konverzaci nebo vyber některou ze seznamu.")
                } actions: {
                    Button("Nová konverzace") { viewModel.createConversation() }
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 180, ideal: 230, max: 300)
        .alert("Přejmenovat konverzaci", isPresented: renameDialogBinding) {
            TextField("Název", text: renameDraftBinding)
            Button("Uložit") { viewModel.commitRename() }
            Button("Zrušit", role: .cancel) { viewModel.showRenameDialog = false }
        } message: {
            Text("Ruční název už automatické pojmenování podle obsahu nepřepíše.")
        }
    }

    private var renameDialogBinding: Binding<Bool> {
        Binding(get: { viewModel.showRenameDialog }, set: { viewModel.showRenameDialog = $0 })
    }

    private var renameDraftBinding: Binding<String> {
        Binding(get: { viewModel.renameDraft }, set: { viewModel.renameDraft = $0 })
    }

    private var selection: Binding<UUID?> {
        Binding(
            get: { viewModel.selectedID },
            set: { newValue in
                if let newValue, newValue != viewModel.selectedID {
                    viewModel.selectConversation(id: newValue)
                }
            }
        )
    }

    private var sidebarSections: [(title: String, items: [Conversation])] {
        let query = viewModel.searchText.trimmingCharacters(in: .whitespaces).lowercased()
        let source = viewModel.sidebarShowsArchive
            ? viewModel.archivedConversations
            : viewModel.activeConversations
        let filtered = query.isEmpty
            ? source
            : source.filter {
                $0.title.lowercased().contains(query)
                    || $0.messages.contains { $0.content.lowercased().contains(query) }
            }
        if viewModel.sidebarShowsArchive {
            return filtered.isEmpty ? [] : [("Archiv", filtered)]
        }
        return ConversationGrouping.groups(filtered)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            if sidebarSections.isEmpty {
                Text(viewModel.searchText.isEmpty
                    ? (viewModel.sidebarShowsArchive ? "Archiv je prázdný." : "Zatím žádné konverzace.")
                    : "Hledání „\(viewModel.searchText)“ nic nenašlo.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                Spacer()
            } else {
                List(selection: selection) {
                    ForEach(Array(sidebarSections.enumerated()), id: \.offset) { _, section in
                        Section(section.title) {
                            ForEach(section.items) { conversation in
                                conversationRow(conversation)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .searchable(text: searchBinding, placement: .sidebar, prompt: "Hledat konverzace")
            }

            Divider()
            Button {
                viewModel.sidebarShowsArchive.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: viewModel.sidebarShowsArchive ? "arrow.left.circle" : "archivebox")
                    Text(viewModel.sidebarShowsArchive
                        ? "Zpět na aktivní chaty"
                        : "Archiv (\(viewModel.archivedConversations.count))")
                    Spacer()
                }
                .font(.callout)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .help(viewModel.sidebarShowsArchive ? "Zobrazit aktivní konverzace" : "Zobrazit archivované konverzace")
            .accessibilityLabel(viewModel.sidebarShowsArchive ? "Zpět na aktivní chaty" : "Zobrazit archiv")
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    viewModel.createConversation()
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .help("Nová konverzace (Cmd+N)")
                .accessibilityLabel("Nová konverzace")
            }
        }
    }

    @ViewBuilder
    private func conversationRow(_ conversation: Conversation) -> some View {
        let status = viewModel.runStatus(for: conversation)
        // Ikonka archivace se ukazuje jen při najetí a jen u vlákna, které právě nepracuje
        // (probíhající/čekající běh by archivace zastavila).
        let showHoverAction = viewModel.hoveredConversationID == conversation.id
            && status != .working && status != .waiting
        let isArchived = conversation.archivedAt != nil
        return HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(conversation.title)
                    .lineLimit(1)
                    .font(.callout.weight(.medium))
                HStack(spacing: 5) {
                    Text(conversation.updatedAt.formatted(.relative(presentation: .named)))
                        .lineLimit(1)
                    if let status {
                        Text("·")
                        switch status {
                        case .working:
                            ProgressView().controlSize(.mini)
                            Text("pracuje…")
                        case .waiting:
                            Image(systemName: "hand.raised.fill")
                                .foregroundStyle(.orange)
                            Text("čeká na tebe")
                                .foregroundStyle(.orange)
                        case .finished:
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text("hotové")
                                .foregroundStyle(.green)
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button {
                if isArchived {
                    viewModel.unarchiveConversation(id: conversation.id)
                } else {
                    viewModel.archiveConversation(id: conversation.id)
                }
            } label: {
                Image(systemName: isArchived ? "tray.and.arrow.up" : "archivebox")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
            .opacity(showHoverAction ? 1 : 0)
            .disabled(!showHoverAction)
            .allowsHitTesting(showHoverAction)
            .help(isArchived ? "Obnovit z archivu" : "Archivovat konverzaci")
            .accessibilityLabel(isArchived ? "Obnovit z archivu" : "Archivovat konverzaci")
        }
        .tag(conversation.id)
        .onHover { hovering in
            if hovering {
                viewModel.hoveredConversationID = conversation.id
            } else if viewModel.hoveredConversationID == conversation.id {
                viewModel.hoveredConversationID = nil
            }
        }
        .contextMenu {
            if conversation.archivedAt != nil {
                Button("Obnovit z archivu") {
                    viewModel.unarchiveConversation(id: conversation.id)
                }
            } else {
                Button("Přejmenovat…") {
                    viewModel.beginRenaming(conversation)
                }
                Button("Archivovat") {
                    viewModel.archiveConversation(id: conversation.id)
                }
            }
            Button("Smazat", role: .destructive) {
                viewModel.deleteConversation(id: conversation.id)
            }
        }
    }
}

// MARK: - Chat

/// Položka zobrazení chatu – při vypnutých podrobnostech se po sobě jdoucí výsledky
/// čtení/prohlížení slévají do jedné shrnuté skupiny místo řady samostatných boxů.
private enum MessageDisplayItem {
    case message(StoredMessage)
    case toolGroup([StoredMessage])

    var id: String {
        switch self {
        case .message(let message): return message.id.uuidString
        case .toolGroup(let messages): return "group-" + (messages.last?.id.uuidString ?? "")
        }
    }
}

struct ChatView: View {
    let conversation: Conversation
    @Environment(ChatViewModel.self) private var viewModel

    private var draftBinding: Binding<String> {
        Binding(get: { viewModel.draft }, set: { viewModel.draft = $0 })
    }

    private var filePreviewBinding: Binding<Bool> {
        Binding(
            get: { viewModel.filePreview != nil },
            set: { if !$0 { viewModel.filePreview = nil } }
        )
    }

    private func questionDraftBinding(for pending: PendingQuestion) -> Binding<String> {
        Binding(
            get: { viewModel.pendingQuestions[pending.conversationID]?.draft ?? "" },
            set: { viewModel.pendingQuestions[pending.conversationID]?.draft = $0 }
        )
    }

    private var approvalMode: ApprovalMode { viewModel.settings.approvalMode }

    private var supportedReasoningEfforts: [ReasoningEffort] {
        viewModel.supportedReasoningEfforts(for: conversation.provider, model: conversation.model)
    }

    private var effectiveReasoningEffort: ReasoningEffort? {
        viewModel.effectiveReasoningEffort(for: conversation.provider, model: conversation.model)
    }

    private var approvalModeIcon: String {
        switch approvalMode {
        case .ask: return "hand.raised"
        case .files: return "doc.text"
        case .all: return "flame.fill"
        }
    }

    private var approvalModeColor: Color {
        switch approvalMode {
        case .ask: return Color.secondary
        case .files: return LumichatTheme.indigo
        case .all: return Color.orange
        }
    }

    private var chatModelPickerBinding: Binding<Bool> {
        Binding(get: { viewModel.showChatModelPicker }, set: { viewModel.showChatModelPicker = $0 })
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let error = viewModel.errorMessage(for: conversation.id) ?? viewModel.mcpWarnings[conversation.id] {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.callout).lineLimit(3)
                    Spacer()
                    if viewModel.canRetryLastRequest(for: conversation.id) {
                        Button {
                            viewModel.retryLastRequest(for: conversation.id)
                        } label: {
                            Label("Zkusit znovu", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .help("Zopakovat poslední požadavek")
                    }
                    Button {
                        viewModel.clearError(for: conversation.id)
                        viewModel.clearMCPWarning(for: conversation.id)
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
            }
            messagesScroll
            if let pending = viewModel.pendingApproval(for: conversation.id) {
                approvalCard(pending)
            }
            if let pending = viewModel.pendingQuestion(for: conversation.id) {
                questionCard(pending)
            }
            composer
        }
        .dropDestination(for: URL.self, action: { urls, _ in
            viewModel.addAttachmentURLs(urls)
            return true
        }, isTargeted: { targeted in
            viewModel.isDropTargeted = targeted
        })
        .onAppear {
            viewModel.loadModelsIfNeeded(for: conversation.provider)
        }
        .overlay {
            if viewModel.isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .sheet(isPresented: chatModelPickerBinding) {
            ModelPickerView(provider: conversation.provider, currentProvider: conversation.provider, currentModel: conversation.model) { model, provider in
                if provider != conversation.provider {
                    viewModel.switchProvider(provider)
                }
                viewModel.setModel(model.id)
            }
        }
        .sheet(isPresented: filePreviewBinding) {
            if let preview = viewModel.filePreview {
                FilePreviewView(preview: preview)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Spacer()

            if viewModel.totalToolCount > 0 {
                Label("\(viewModel.totalToolCount) nástrojů", systemImage: "hammer")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Aktivní nástroje (vestavěné + MCP)")
            }
            if viewModel.isLoadingModels {
                ProgressView().controlSize(.small)
            }
            Button { viewModel.exportCurrentConversation() } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .buttonStyle(.borderless)
            .help("Exportovat celou konverzaci jako .md soubor")
            .accessibilityLabel("Exportovat konverzaci")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(Divider(), alignment: .bottom)
    }

    private var messagesScroll: some View {
        ScrollViewReader { proxy in
            GeometryReader { viewport in
                ZStack(alignment: .bottomTrailing) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            if conversation.messages.isEmpty {
                                emptyState(minHeight: max(320, viewport.size.height - 80))
                            }
                            ForEach(displayItems(), id: \.id) { item in
                                switch item {
                                case .message(let message):
                                    MessageRowView(
                                        message: message,
                                        isStreaming: viewModel.isStreaming(conversation.id)
                                            && message.id == conversation.messages.last?.id
                                    )
                                    .id(message.id)
                                case .toolGroup(let messages):
                                    toolGroupView(messages)
                                        .id(messages.last?.id ?? UUID())
                                }
                            }
                        }
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: ChatScrollMetricsKey.self,
                                    value: ChatScrollMetrics(
                                        top: geo.frame(in: .named("chatScroll")).minY,
                                        height: geo.size.height
                                    )
                                )
                            }
                        )
                    }
                    .coordinateSpace(name: "chatScroll")
                    .onPreferenceChange(ChatScrollMetricsKey.self) { metrics in
                        if metrics.top != viewModel.chatTopMinY {
                            viewModel.chatTopMinY = metrics.top
                        }
                        if metrics.height != viewModel.chatContentHeight {
                            viewModel.chatContentHeight = metrics.height
                        }
                        if viewport.size.height != viewModel.chatViewportHeight {
                            viewModel.chatViewportHeight = viewport.size.height
                        }
                        viewModel.recomputeNearBottom()
                    }
                    .onChange(of: conversation.messages.count) { _, _ in
                        viewModel.chatIsNearBottom = true
                        scrollToLast(proxy, animated: true)
                    }
                    .onChange(of: conversation.messages.last?.content) { _, _ in
                        if viewModel.chatIsNearBottom {
                            scrollToLast(proxy, animated: false)
                        }
                    }
                    .onAppear {
                        viewModel.chatViewportHeight = viewport.size.height
                        scrollToLast(proxy, animated: false)
                    }

                    VStack(spacing: 8) {
                        if !viewModel.chatIsNearTop && !conversation.messages.isEmpty {
                            Button {
                                scrollToTop(proxy)
                            } label: {
                                Label("Začátek", systemImage: "arrow.up")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Skočit na první zprávu")
                        }
                        if !viewModel.chatIsNearBottom && !conversation.messages.isEmpty {
                            Button {
                                viewModel.chatIsNearBottom = true
                                scrollToLast(proxy, animated: false)
                            } label: {
                                Label("Konec", systemImage: "arrow.down")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Skočit na poslední zprávu")
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private func scrollToTop(_ proxy: ScrollViewProxy) {
        guard let first = conversation.messages.first else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            proxy.scrollTo(first.id, anchor: .top)
        }
    }

    private func scrollToLast(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let last = conversation.messages.last else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(last.id, anchor: .bottom)
        }
    }

    /// Seskupí po sobě jdoucí výsledky čtení/prohlížení do jedné položky (jen při vypnutých
    /// podrobnostech) – místo řady boxů „čte soubor X / čte soubor Y“ jedna věta o postupu.
    private func displayItems() -> [MessageDisplayItem] {
        let messages = ToolImageDisplayNormalizer.normalized(conversation.messages)
        guard !viewModel.settings.showToolDetails else {
            return messages.map { .message($0) }
        }
        var callByID: [String: ToolCall] = [:]
        for message in messages {
            for call in message.toolCalls ?? [] { callByID[call.id] = call }
        }
        var items: [MessageDisplayItem] = []
        var pendingGroup: [StoredMessage] = []
        func flushGroup() {
            if !pendingGroup.isEmpty {
                items.append(.toolGroup(pendingGroup))
                pendingGroup = []
            }
        }
        for message in messages {
            let toolName = message.role == .tool
                ? message.toolCallId.flatMap { callByID[$0]?.name }
                : nil
            if let toolName, toolName == "read_file" || toolName == "list_directory" {
                pendingGroup.append(message)
            } else {
                flushGroup()
                items.append(.message(message))
            }
        }
        flushGroup()
        return items
    }

    private func toolGroupView(_ messages: [StoredMessage]) -> some View {
        let names = Set(messages.map { viewModel.toolName(for: $0.toolCallId ?? "") })
        let title: String
        if names == ["read_file"] {
            title = "Četl podklady v projektu"
        } else if names == ["list_directory"] {
            title = "Prohlédl projekt"
        } else {
            title = "Procházel projekt"
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "hammer").foregroundStyle(.secondary)
                Text(title)
                    .font(.caption.weight(.semibold))
                Text(messages.count > 1 ? "hotovo · \(messages.count) kroků" : "hotovo")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            DisclosureGroup("Zobrazit podrobnosti") {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(messages, id: \.id) { message in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(toolDetailTitle(for: message))
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if viewModel.toolName(for: message.toolCallId ?? "") == "read_file" {
                                    Button("Zobrazit soubor") {
                                        viewModel.openToolFilePreview(toolCallId: message.toolCallId)
                                    }
                                    .buttonStyle(.borderless)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(LumichatTheme.indigo)
                                }
                            }
                            Text(message.content)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .lineLimit(6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.top, 4)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toolDetailTitle(for message: StoredMessage) -> String {
        guard let call = viewModel.toolCall(for: message.toolCallId ?? "") else { return "nástroj" }
        let path = JSONValue(jsonString: call.arguments)?["path"]?.stringValue
        return path.map { "\(call.name): \($0)" } ?? call.name
    }

    private func emptyState(minHeight: CGFloat) -> some View {
        VStack(spacing: 12) {
            ZStack {
                Circle().fill(LumichatTheme.gradient).frame(width: 60, height: 60)
                Image(systemName: "sparkles")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .shadow(color: LumichatTheme.indigo.opacity(0.35), radius: 10, y: 4)
            Text("Začni konverzaci")
                .font(.title2.weight(.semibold))
            Text("\(conversation.provider.displayName) · \(conversation.model)")
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.07), in: Capsule())
            Text("Enter odešle zprávu · Shift+Enter přidá nový řádek")
                .font(.caption)
                .foregroundStyle(.tertiary)
            if viewModel.apiKey(for: conversation.provider) == nil {
                Button("Doplnit API klíč") { viewModel.openSettings() }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: minHeight)
    }

    private func approvalCard(_ pending: PendingApproval) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "hammer.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                if pending.call.name == "fetch_url" || pending.call.name == "inspect_url",
                   let args = JSONValue(jsonString: pending.call.arguments),
                   let url = args["url"]?.stringValue {
                    Text(pending.call.name == "fetch_url" ? "Stáhnout stránku?" : "Otevřít stránku v prohlížeči?")
                        .font(.callout.weight(.semibold))
                    Text(url)
                        .font(.caption.monospaced().weight(.semibold))
                        .lineLimit(1)
                        .textSelection(.enabled)
                } else if pending.call.name == "write_file" || pending.call.name == "read_file" || pending.call.name == "list_directory",
                   let args = JSONValue(jsonString: pending.call.arguments),
                   let path = args["path"]?.stringValue {
                    Text(pending.call.name == "write_file" ? "Zapsat soubor?" : pending.call.name == "read_file" ? "Přečíst soubor?" : "Prohlédnout složku?")
                        .font(.callout.weight(.semibold))
                    Text(path)
                        .font(.caption.monospaced().weight(.semibold))
                        .lineLimit(1)
                        .textSelection(.enabled)
                    if pending.call.name == "write_file", let content = args["content"]?.stringValue {
                        Text(String(content.prefix(600)))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                            .textSelection(.enabled)
                    }
                } else {
                    Text("Povolit nástroj \(pending.call.name)?")
                        .font(.callout.weight(.semibold))
                    Text(pending.call.arguments)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            }
            Spacer()
            Button("Zamítnout") { viewModel.resolveApproval(allow: false, always: false, conversationID: pending.conversationID) }
            // U souborů v režimu „Ptát se“ by „Vždy povolit“ stejně neplatilo – nahrazují to režimy
            // schvalování (Povolit soubory / Povolit vše) v composeru.
            if pending.call.name != "write_file" && pending.call.name != "read_file" {
                Button("Vždy povolit") { viewModel.resolveApproval(allow: true, always: true, conversationID: pending.conversationID) }
            }
            Button("Povolit jednou") { viewModel.resolveApproval(allow: true, always: false, conversationID: pending.conversationID) }
                .keyboardShortcut(.defaultAction)
        }
        .padding(12)
        .background(Color.orange.opacity(0.14))
        .overlay(Divider(), alignment: .top)
    }

    private func questionCard(_ pending: PendingQuestion) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "questionmark.circle.fill")
                    .foregroundStyle(LumichatTheme.indigo)
                Text("Model se ptá")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(LumichatTheme.indigo)
            }
            Text(pending.question)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            ForEach(pending.options, id: \.self) { option in
                Button { viewModel.resolveQuestion(answer: option, conversationID: pending.conversationID) } label: {
                    Text(option)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
            }

            HStack(spacing: 8) {
                TextField("Vlastní odpověď…", text: questionDraftBinding(for: pending))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { viewModel.resolveQuestion(answer: viewModel.pendingQuestions[pending.conversationID]?.draft, conversationID: pending.conversationID) }
                Button("Odeslat odpověď") { viewModel.resolveQuestion(answer: viewModel.pendingQuestions[pending.conversationID]?.draft, conversationID: pending.conversationID) }
                    .disabled((viewModel.pendingQuestions[pending.conversationID]?.draft ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Přeskočit") { viewModel.resolveQuestion(answer: nil, conversationID: pending.conversationID) }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LumichatTheme.indigo.opacity(0.12))
        .overlay(Divider(), alignment: .top)
    }

    // Výška přesně podle zalomeného textu (ne jen počtu "\n"): šířka řádku
    // textového pole = šířka HStacku − tlačítko (32) − mezera (8) − insety textu (4+4).
    // Vertikálně přičítáme insety NSTextView (6+6). Nad 200 pt pole dál neroste a scrolluje.
    private var composerHeight: CGFloat {
        guard viewModel.composerTextWidth > 0 else { return 38 }
        let containerWidth = max(40, viewModel.composerTextWidth - 32 - 8 - 8)
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let draft = viewModel.draft.isEmpty ? " " : viewModel.draft
        let textHeight = NSAttributedString(string: draft, attributes: [.font: font])
            .boundingRect(
                with: NSSize(width: containerWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            ).height
        return min(200, max(38, ceil(textHeight) + 12))
    }

    @ViewBuilder
    private func pendingThumbnail(_ attachment: PendingAttachment) -> some View {
        // 56pt na Retině = 112 px; rezerva na větší měřítko okna.
        if let image = viewModel.pendingAttachmentThumbnail(for: attachment, maxPixelSize: 224) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 56, height: 56)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            let isSpreadsheet = ["xlsx", "xlsm", "csv"].contains((attachment.originalName as NSString).pathExtension.lowercased())
            VStack(spacing: 2) {
                Image(systemName: isSpreadsheet ? "tablecells" : "doc.text").font(.title3)
                Text(attachment.originalName)
                    .font(.caption2)
                    .lineLimit(1)
            }
            .frame(width: 56, height: 56)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var reasoningEffortMenu: some View {
        let current = effectiveReasoningEffort
        let color: Color = current == nil ? .secondary : LumichatTheme.indigo
        return Menu {
            Button { viewModel.setReasoningEffort(nil) } label: {
                if current == nil {
                    Label("Výchozí (nechat na modelu)", systemImage: "checkmark")
                } else {
                    Text("Výchozí (nechat na modelu)")
                }
            }
            Divider()
            ForEach(supportedReasoningEfforts) { effort in
                Button { viewModel.setReasoningEffort(effort) } label: {
                    if effort == current {
                        Label(effort.displayName, systemImage: "checkmark")
                    } else {
                        Text(effort.displayName)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text("Effort: \(current?.displayName ?? "Výchozí")")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2)
            }
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("Úsilí přemýšlení (effort) pro zvolený model")
        .accessibilityLabel("Úsilí přemýšlení")
    }

    private var composer: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if !viewModel.composerAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(viewModel.composerAttachments) { attachment in
                            ZStack(alignment: .topTrailing) {
                                pendingThumbnail(attachment)
                                Button {
                                    viewModel.removeComposerAttachment(id: attachment.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless)
                                .offset(x: 6, y: -6)
                                .accessibilityLabel("Odebrat přílohu")
                            }
                            .help(attachment.originalName)
                            .padding(.top, 6)
                            .padding(.trailing, 6)
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .frame(height: 66)
            }

            if let queued = viewModel.queuedMessages[conversation.id], !queued.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(queued) { message in
                        HStack(spacing: 8) {
                            Image(systemName: "clock")
                                .foregroundStyle(.secondary)
                                .font(.caption)
                            Text(message.text.isEmpty
                                 ? "Příloha (\(message.attachments.count))"
                                 : message.text)
                                .font(.callout)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 8)
                            Button {
                                viewModel.removeQueuedMessage(conversationID: conversation.id, id: message.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("Odebrat z fronty")
                            .accessibilityLabel("Odebrat z fronty")
                        }
                        .padding(8)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    }
                    Text("Čeká ve frontě – odešle se po dokončení právě běžícího běhu.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Menu {
                        Button("Přidat obrázky nebo soubory…") { viewModel.openAttachmentPanel() }
                        Button("Vložit obrázek ze schránky") { viewModel.pasteImageFromClipboard() }
                        Button("Udělat snímek obrazovky…") { viewModel.captureScreenshot() }
                        Divider()
                        Text("Tip: screenshot zkopíruj přes Cmd+Shift+4 + Ctrl a sem vlož Cmd+V.")
                    } label: {
                        Image(systemName: "plus.circle").font(.title2)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .help("Přiložit přílohu")
                    .accessibilityLabel("Přiložit přílohu")

                    Button {
                        viewModel.showChatModelPicker = true
                    } label: {
                        HStack(spacing: 4) {
                            Text(conversation.provider.displayName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(LumichatTheme.indigo)
                            Text(conversation.model)
                                .font(.system(.callout, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Image(systemName: "chevron.down")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(LumichatTheme.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.borderless)
                    .frame(maxWidth: 260, alignment: .leading)
                    .help("Vybrat poskytovatele a model (načteno z API)")
                    .accessibilityLabel("Vybrat model")

                    Spacer()

                    if !supportedReasoningEfforts.isEmpty {
                        reasoningEffortMenu
                    }

                    Menu {
                        ForEach(ApprovalMode.allCases, id: \.self) { mode in
                            Button { viewModel.setApprovalMode(mode) } label: {
                                if mode == approvalMode {
                                    Label(mode.detail, systemImage: "checkmark")
                                } else {
                                    Text(mode.detail)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: approvalModeIcon)
                            Text(approvalMode.label)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.caption2)
                        }
                        .foregroundStyle(approvalModeColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(approvalModeColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .help("Režim schvalování nástrojů: Ptát se / Povolit soubory / Povolit vše")
                    .accessibilityLabel("Režim schvalování nástrojů")
                }

                HStack(alignment: .bottom, spacing: 8) {
                    ComposerTextView(
                        text: draftBinding,
                        onSubmit: { viewModel.send() },
                        onPasteImage: { viewModel.addImageData($0) },
                        onPasteFiles: { viewModel.addAttachmentURLs($0) }
                    )
                    .frame(height: composerHeight)
                    .accessibilityLabel("Text zprávy")

                    if viewModel.isStreaming(conversation.id) {
                        Button(role: .destructive) { viewModel.stopStreaming(conversationID: conversation.id) } label: {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(Circle().fill(Color.red))
                        }
                        .buttonStyle(.borderless)
                        .help("Zastavit generování")
                        .accessibilityLabel("Zastavit generování")
                    } else {
                        Button { viewModel.send() } label: {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(Circle().fill(LumichatTheme.gradient))
                                .opacity(viewModel.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && viewModel.composerAttachments.isEmpty ? 0.35 : 1.0)
                        }
                        .buttonStyle(.borderless)
                        .disabled(viewModel.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && viewModel.composerAttachments.isEmpty)
                        .help("Odeslat (Enter)")
                        .accessibilityLabel("Odeslat zprávu")
                    }
                }
                .background {
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { viewModel.composerTextWidth = proxy.size.width }
                            .onChange(of: proxy.size.width) { _, newWidth in
                                viewModel.composerTextWidth = newWidth
                            }
                    }
                }
            }
            .padding(8)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.10)))
            .shadow(color: Color.black.opacity(0.07), radius: 10, y: 3)

            Text(viewModel.isStreaming(conversation.id)
                 ? "Agent právě pracuje · Enter přidá zprávu do fronty · červené tlačítko běh zastaví"
                 : "Enter odešle · Shift+Enter přidá nový řádek · Cmd+V vloží obrázek")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(12)
        .background(.bar)
    }

}

// MARK: - Jedna zpráva

struct MessageRowView: View {
    let message: StoredMessage
    var isStreaming: Bool = false
    @Environment(ChatViewModel.self) private var viewModel

    private var toolName: String {
        viewModel.toolName(for: message.toolCallId ?? "")
    }

    private var toolActivity: String {
        viewModel.toolCall(for: message.toolCallId ?? "")?.activityDescription ?? toolName
    }

    private var messageCopied: Bool {
        viewModel.copiedCode == message.content
    }

    var body: some View {
        switch message.role {
        case .user:
            HStack(alignment: .top) {
                Spacer(minLength: 60)
                VStack(alignment: .trailing, spacing: 8) {
                    if let attachments = message.attachments {
                        ForEach(attachments) { attachment in
                            storedAttachmentView(attachment)
                        }
                    }
                    if !message.content.isEmpty {
                        Text(message.content)
                            .foregroundStyle(.white)
                            .textSelection(.enabled)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(LumichatTheme.gradient, in: RoundedRectangle(cornerRadius: 16))
                .shadow(color: LumichatTheme.indigo.opacity(0.25), radius: 6, y: 2)
            }
        case .assistant:
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9).fill(LumichatTheme.gradient)
                    Text("L")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
                .frame(width: 28, height: 28)
                .shadow(color: LumichatTheme.indigo.opacity(0.3), radius: 4, y: 1)

            VStack(alignment: .leading, spacing: 8) {
                if let reasoning = message.reasoning, !reasoning.isEmpty {
                    DisclosureGroup("Přemýšlení") {
                        Text(reasoning)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                if message.content.isEmpty {
                    if isStreaming {
                        ProgressView().controlSize(.small)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        MarkdownTextView(markdown: message.content).equatable()
                        if let attachments = message.attachments, !attachments.isEmpty {
                            ForEach(attachments) { attachment in
                                storedAttachmentView(attachment)
                            }
                        }
                        HStack(spacing: 10) {
                            Spacer()
                            Button {
                                let pasteboard = NSPasteboard.general
                                pasteboard.clearContents()
                                pasteboard.setString(message.content, forType: .string)
                                viewModel.markCodeCopied(message.content)
                            } label: {
                                Label(messageCopied ? "Zkopírováno" : "Kopírovat", systemImage: messageCopied ? "checkmark" : "doc.on.doc")
                                    .font(.caption)
                                    .foregroundStyle(messageCopied ? Color.green : Color.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("Zkopírovat celou odpověď do schránky")
                            .accessibilityLabel("Zkopírovat odpověď")
                            Button {
                                viewModel.exportAssistantMessage(message.content)
                            } label: {
                                Label("Uložit jako soubor", systemImage: "square.and.arrow.down")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("Uložit odpověď jako .md soubor (např. zadání pro agenta)")
                            .accessibilityLabel("Uložit odpověď jako soubor")
                        }
                    }
                    .environment(\.openURL, OpenURLAction { url in
                        guard url.scheme == "lumichat-file" else { return .systemAction }
                        viewModel.openFilePreview(path: url.path)
                        return .handled
                    })
                }
                if let toolCalls = message.toolCalls, !toolCalls.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(toolCalls.enumerated()), id: \.offset) { _, call in
                            HStack(spacing: 6) {
                                Image(systemName: "hammer")
                                Text(call.activityDescription)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .tool:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "hammer").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(toolActivity)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(message.toolResultSummary(toolName: toolName))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if toolName == "write_file" || toolName == "read_file" {
                            Button("Zobrazit soubor") {
                                viewModel.openToolFilePreview(toolCallId: message.toolCallId)
                            }
                            .buttonStyle(.borderless)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(LumichatTheme.indigo)
                            .help("Otevřít obsah souboru v náhledu")
                        }
                    }
                    if let attachments = message.attachments, !attachments.isEmpty {
                        ForEach(attachments) { attachment in
                            storedAttachmentView(attachment)
                        }
                    }
                    if viewModel.settings.showToolDetails {
                        Text(message.content)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    } else {
                        DisclosureGroup("Zobrazit výsledek") {
                            Text(message.content)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(10)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            .frame(maxWidth: .infinity, alignment: .leading)
        case .system:
            EmptyView()
        }
    }

    @ViewBuilder
    private func storedAttachmentView(_ attachment: StoredAttachment) -> some View {
        // Rámeček je nejvýš 520×420 pt → 1080 px na Retině bohatě stačí, plných 2048 px je zbytečných.
        if attachment.mimeType.hasPrefix("image/"),
           let image = viewModel.attachmentThumbnail(for: attachment, maxPixelSize: 1080) {
            // Přesný rozměr podle poměru stran, aby ZStack těsně seděl na obrázku a tlačítko
            // neviselo v prázdném pruhu flexibilního rámce.
            let aspect = image.size.height > 0 ? image.size.width / image.size.height : 1
            let width = min(520, 420 * aspect)
            let height = width / aspect
            ZStack(alignment: .bottomTrailing) {
                Image(nsImage: image)
                    .resizable()
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .contextMenu {
                        Button("Uložit obrázek jako…") {
                            viewModel.saveAttachmentImage(attachment)
                        }
                    }
                    .accessibilityLabel(attachment.originalName)
                Button {
                    viewModel.saveAttachmentImage(attachment)
                } label: {
                    Label("Uložit obrázek", systemImage: "arrow.down.circle.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(8)
                .help("Uložit obrázek do souboru")
            }
        } else {
            let isSpreadsheet = ["xlsx", "xlsm", "csv"].contains((attachment.originalName as NSString).pathExtension.lowercased())
            Label(attachment.originalName, systemImage: isSpreadsheet ? "tablecells" : "doc.text")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.92))
        }
    }
}

// MARK: - Náhled souboru

struct FilePreviewView: View {
    let preview: FilePreview
    @Environment(ChatViewModel.self) private var viewModel
    @Environment(\.dismiss) private var dismiss

    private var copied: Bool { viewModel.copiedCode == preview.content }

    private var isMarkdown: Bool {
        ["md", "markdown", "txt"].contains(preview.url.pathExtension.lowercased())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .foregroundStyle(LumichatTheme.indigo)
                Text(preview.url.path)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(preview.url.path)
                Spacer()
                Button {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(preview.content, forType: .string)
                    viewModel.markCodeCopied(preview.content)
                } label: {
                    Label(copied ? "Zkopírováno" : "Kopírovat", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(copied ? Color.green : Color.primary)
                }
                .help("Zkopírovat obsah do schránky")
                Button("Otevřít") {
                    NSWorkspace.shared.open(preview.url)
                }
                .help("Otevřít soubor v přidružené aplikaci")
                Button("Zavřít") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }

            if preview.isTruncated {
                Text("Obsah je zkrácený na prvních 200 000 znaků — celý soubor otevři tlačítkem „Otevřít“.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            ScrollView {
                if isMarkdown {
                    MarkdownTextView(markdown: preview.content)
                        .frame(maxWidth: 820, alignment: .leading)
                } else {
                    Text(preview.content)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(16)
        .frame(width: 760, height: 560)
    }
}
