import SwiftUI
import ToughTrialV2Core

/// A personal inbox for questions that may later grow into a six-step direction tree.
struct V2ExplorationView: View {
    @ObservedObject var store: V2AppStore
    let openTree: (String) -> Void

    @State private var searchText = ""
    @State private var filter: Filter = .all
    @State private var selectedID: String?
    @State private var path: [String] = []
    @State private var editorRequest: EditorRequest?
    @State private var treeRequest: TreeRequest?
    @State private var conversionIssue: String?

    private var questions: [V2ExplorationQuestion] {
        store.explorationQuestions
    }

    private var filteredQuestions: [V2ExplorationQuestion] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return questions.filter { question in
            let matchesFilter: Bool
            switch filter {
            case .all: matchesFilter = true
            case .open: matchesFilter = question.treeRootID == nil
            case .tree: matchesFilter = question.treeRootID != nil
            }
            let matchesText = query.isEmpty || question.title.localizedCaseInsensitiveContains(query)
                || question.note.localizedCaseInsensitiveContains(query)
            return matchesFilter && matchesText
        }
    }

    private var selectedQuestion: V2ExplorationQuestion? {
        guard let selectedID else { return nil }
        return filteredQuestions.first { $0.id == selectedID }
    }

    var body: some View {
        Group {
            #if os(macOS)
            macWorkspace
            #else
            phoneWorkspace
            #endif
        }
        .background(V2Theme.ColorRole.canvas)
        .foregroundStyle(V2Theme.ColorRole.textPrimary)
        .tint(Color(red: 0.21, green: 0.40, blue: 0.30))
        .v2Sheet(item: $editorRequest) { request in
            QuestionDocumentSheet(
                document: request.document,
                isNew: request.questionID == nil,
                questionTitle: request.noteForTitle,
                onSave: { text in
                    let document = request.noteForTitle.map { V2TaskDocumentContent.join(title: $0, note: text) } ?? text
                    return saveQuestion(id: request.questionID, document: document,
                        expectedUpdatedAt: request.expectedUpdatedAt)
                }
            )
        }
        .v2Sheet(item: $treeRequest) { request in
            QuestionTreeSheet(
                title: request.title,
                suggestedSeeds: request.suggestedSeeds,
                onCreate: { title, seeds in createTree(questionID: request.questionID, title: title, seeds: seeds) }
            )
        }
        .alert("暂时无法建树", isPresented: Binding(get: { conversionIssue != nil }, set: { if !$0 { conversionIssue = nil } })) {
            Button("知道了", role: .cancel) {}
        } message: { Text(conversionIssue ?? "") }
        .onAppear {
            if selectedID == nil { selectedID = questions.first?.id }
        }
        .onChange(of: filteredQuestions.map(\.id)) { _, ids in
            if let selectedID, !ids.contains(selectedID) { self.selectedID = ids.first }
            else if selectedID == nil { selectedID = ids.first }
        }
    }

    private var macWorkspace: some View {
        HStack(spacing: 0) {
            questionList
                .frame(width: 350)
                .background(V2Theme.ColorRole.canvas)
            Rectangle()
                .fill(V2Theme.ColorRole.outline)
                .frame(width: 1)
            Group {
                if let question = selectedQuestion {
                    questionDetail(question)
                } else {
                    emptyDetail
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var phoneWorkspace: some View {
        NavigationStack(path: $path) {
            questionList
                .navigationDestination(for: String.self) { id in
                    if let question = questions.first(where: { $0.id == id }) {
#if os(iOS)
                        questionDetail(question)
                            .toolbar(.hidden, for: .navigationBar)
#else
                        questionDetail(question)
#endif
                    } else {
                        ContentUnavailableView("找不到这个问题", systemImage: "questionmark.folder")
                    }
                }
        }
    }

    private var questionList: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("探索")
                    .font(V2Theme.TypeRole.displayMedium)
                Spacer()
                Button {
                    editorRequest = EditorRequest(questionID: nil, document: "")
                } label: {
                    Label("记问题", systemImage: "plus")
                        .font(V2Theme.TypeRole.labelLarge)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(V2Theme.ColorRole.onPrimaryContainer)
                .accessibilityIdentifier("exploration.new")
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)

            #if os(iOS)
            explorationHeader
                .padding(.horizontal, 20)
                .padding(.top, 14)
            #endif

            searchField
                .padding(.horizontal, 20)
                .padding(.top, 18)

            filterPicker
                .padding(.horizontal, 20)
                .padding(.top, 12)

            if let message = store.explorationIssueMessage {
                issueBanner(message)
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
            }

            HStack {
                Text("最近修改")
                    .font(V2Theme.TypeRole.labelMedium)
                    .foregroundStyle(V2Theme.ColorRole.textSecondary)
                Spacer()
                Text("\(filteredQuestions.count) 个")
                    .font(V2Theme.TypeRole.bodySmall)
                    .foregroundStyle(V2Theme.ColorRole.textSecondary)
                    .accessibilityIdentifier("exploration.count")
            }
            .padding(.horizontal, 22)
            .padding(.top, 22)
            .padding(.bottom, 7)

            if filteredQuestions.isEmpty {
                emptyList
            } else {
                List(filteredQuestions) { question in
                    questionRow(question)
                        .listRowInsets(EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .accessibilityIdentifier("exploration.list")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(V2Theme.ColorRole.canvas)
    }

    private var explorationHeader: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("我的问题")
                    .font(.system(size: 22, weight: .semibold, design: .serif))
                    .foregroundStyle(Color(red: 0.16, green: 0.31, blue: 0.20))
                Text("\(questions.filter { $0.treeRootID == nil }.count) 个待探索 · \(questions.filter { $0.treeRootID != nil }.count) 个已成树")
                    .font(V2Theme.TypeRole.bodySmall)
                    .foregroundStyle(Color(red: 0.27, green: 0.38, blue: 0.29))
                    .accessibilityIdentifier("exploration.summary")
            }
            Spacer(minLength: 0)
            ExplorationCompass()
                .frame(width: 82, height: 66)
                .accessibilityHidden(true)
        }
        .padding(.leading, 17)
        .padding(.trailing, 6)
        .frame(minHeight: 78)
        .background(Color(red: 0.90, green: 0.93, blue: 0.87), in: RoundedRectangle(cornerRadius: 15))
    }

    private func issueBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.circle")
            Text(message).fixedSize(horizontal: false, vertical: true)
        }
        .font(V2Theme.TypeRole.bodySmall)
        .foregroundStyle(V2Theme.ColorRole.destructive)
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(V2Theme.ColorRole.taskIncompleteContainer, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityIdentifier("exploration.issue")
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(V2Theme.ColorRole.textSecondary)
            TextField("搜索问题或想法", text: $searchText)
                .textFieldStyle(.plain)
                .accessibilityIdentifier("exploration.search")
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(V2Theme.ColorRole.textTertiary)
                        .frame(width: 36, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
                .accessibilityIdentifier("exploration.search.clear")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(V2Theme.ColorRole.surfaceMuted, in: RoundedRectangle(cornerRadius: 12))
    }

    private var filterPicker: some View {
        HStack(spacing: 2) {
            ForEach(Filter.allCases) { option in
                Button {
                    filter = option
                } label: {
                    Text(option.title)
                        .font(filter == option ? V2Theme.TypeRole.labelMedium : V2Theme.TypeRole.bodySmall)
                        .foregroundStyle(filter == option ? V2Theme.ColorRole.textPrimary : V2Theme.ColorRole.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background {
                            if filter == option {
                                RoundedRectangle(cornerRadius: 9).fill(V2Theme.ColorRole.surface)
                                    .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("exploration.filter.\(option.rawValue)")
                .accessibilityAddTraits(filter == option ? .isSelected : [])
            }
        }
        .padding(3)
        .background(V2Theme.ColorRole.surfaceMuted, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private func questionRow(_ question: V2ExplorationQuestion) -> some View {
        #if os(macOS)
        Button {
            selectedID = question.id
        } label: {
            rowContents(question, selected: selectedID == question.id)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("exploration.question.\(question.id)")
        .accessibilityAddTraits(selectedID == question.id ? .isSelected : [])
        #else
        NavigationLink(value: question.id) {
            rowContents(question, selected: false)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("exploration.question.\(question.id)")
        #endif
    }

    private func rowContents(_ question: V2ExplorationQuestion, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(question.title)
                .font(V2Theme.TypeRole.titleMedium)
                .foregroundStyle(V2Theme.ColorRole.textPrimary)
                .multilineTextAlignment(.leading)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 7) {
                Circle()
                    .fill(question.treeRootID == nil ? Color.clear : Color(red: 0.21, green: 0.40, blue: 0.30))
                    .overlay(Circle().stroke(question.treeRootID == nil ? V2Theme.ColorRole.textTertiary : Color(red: 0.21, green: 0.40, blue: 0.30), lineWidth: 1.4))
                    .frame(width: 7, height: 7)
                Text(question.treeRootID == nil ? "待探索" : "已成树")
                Text("·")
                Text(question.updatedAt, format: .dateTime.month(.abbreviated).day())
            }
            .font(V2Theme.TypeRole.bodySmall)
            .foregroundStyle(V2Theme.ColorRole.textSecondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Color(red: 0.91, green: 0.94, blue: 0.89) : .clear, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }

    private var emptyListTitle: String {
        if questions.isEmpty { return "先记下一个想弄明白的问题" }
        return searchText.isEmpty ? "这里还没有问题" : "没有找到问题"
    }

    private var emptyListMessage: String {
        if questions.isEmpty { return "想到就收下，准备好时再慢慢探索。" }
        return searchText.isEmpty ? "换一个筛选看看，或记一个新问题。" : "试试其他关键词，或清除搜索。"
    }

    private var emptyList: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 28)
            Image(systemName: searchText.isEmpty ? "sparkle.magnifyingglass" : "magnifyingglass")
                .font(.system(size: 31, weight: .light))
                .foregroundStyle(V2Theme.ColorRole.textSecondary)
            Text(emptyListTitle)
                .font(V2Theme.TypeRole.titleMedium)
                .multilineTextAlignment(.center)
            Text(emptyListMessage)
                .font(V2Theme.TypeRole.bodyMedium)
                .foregroundStyle(V2Theme.ColorRole.textSecondary)
                .multilineTextAlignment(.center)
            if questions.isEmpty && searchText.isEmpty {
                Button("记一个问题", systemImage: "plus") {
                    editorRequest = EditorRequest(questionID: nil, document: "")
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("exploration.empty.new")
            } else if !searchText.isEmpty {
                Button("清除搜索") { searchText = "" }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("exploration.empty.clearSearch")
            }
            Spacer(minLength: 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private var emptyDetail: some View {
        ContentUnavailableView("记下一个想探索的问题", systemImage: "questionmark.bubble",
                               description: Text("保存后会出现在这里，准备深入时再转成成长树。"))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(32)
    }

    private func questionDetail(_ question: V2ExplorationQuestion) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                #if os(iOS)
                HStack {
                    Button {
                        if !path.isEmpty { path.removeLast() }
                    } label: {
                        Label("探索", systemImage: "chevron.left")
                            .font(V2Theme.TypeRole.labelLarge)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(V2Theme.ColorRole.onPrimaryContainer)
                    .accessibilityIdentifier("exploration.back")
                    Spacer()
                    editButton(question)
                }
                .padding(.bottom, 16)
                #else
                HStack {
                    Text("探索 / 问题详情")
                        .font(V2Theme.TypeRole.labelMedium)
                        .foregroundStyle(V2Theme.ColorRole.textSecondary)
                    Spacer()
                    editButton(question)
                }
                .padding(.bottom, 18)
                #endif

                questionHero(question)

                VStack(alignment: .leading, spacing: 12) {
                    Text("我的想法")
                        .font(V2Theme.TypeRole.titleMedium)
                    if question.note.isEmpty {
                        Text("还没有补充想法")
                            .font(V2Theme.TypeRole.bodyMedium)
                            .foregroundStyle(V2Theme.ColorRole.textSecondary)
                        Button {
                            editorRequest = EditorRequest(
                                questionID: question.id,
                                document: question.note, noteForTitle: question.title,
                                expectedUpdatedAt: question.updatedAt
                            )
                        } label: {
                            Label("补充想法", systemImage: "plus")
                                .font(V2Theme.TypeRole.labelLarge)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(V2Theme.ColorRole.onPrimaryContainer)
                        .accessibilityIdentifier("exploration.addNote")
                    } else {
                        Text(question.note)
                            .accessibilityIdentifier("exploration.note")
                            .font(V2Theme.TypeRole.bodyMedium)
                            .foregroundStyle(V2Theme.ColorRole.textPrimary)
                            .lineSpacing(7)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.vertical, 28)
                .overlay(alignment: .bottom) { Rectangle().fill(V2Theme.ColorRole.outline).frame(height: 1) }

                treeAction(question)
                    .padding(.vertical, 22)
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, horizontalDetailPadding)
            .padding(.top, 18)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(V2Theme.ColorRole.canvas)
        .accessibilityIdentifier("exploration.detail")
    }

    private var horizontalDetailPadding: CGFloat {
        #if os(macOS)
        44
        #else
        20
        #endif
    }

    private func questionHero(_ question: V2ExplorationQuestion) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 7) {
                Circle()
                    .fill(question.treeRootID == nil ? Color.clear : Color(red: 0.21, green: 0.40, blue: 0.30))
                    .overlay(Circle().stroke(question.treeRootID == nil ? V2Theme.ColorRole.textTertiary : Color(red: 0.21, green: 0.40, blue: 0.30), lineWidth: 1.5))
                    .frame(width: 8, height: 8)
                Text(question.treeRootID == nil ? "待探索" : "已成树")
                    .font(V2Theme.TypeRole.labelMedium)
                    .foregroundStyle(Color(red: 0.23, green: 0.35, blue: 0.26))
            }
            Text(question.title)
                .font(.system(size: 31, weight: .semibold, design: .serif))
                .foregroundStyle(Color(red: 0.12, green: 0.25, blue: 0.16))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("exploration.question.title")
            Text(question.updatedAt, format: .dateTime.year().month(.wide).day().locale(Locale(identifier: "zh_CN")))
                .font(V2Theme.TypeRole.bodySmall)
                .foregroundStyle(V2Theme.ColorRole.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(Color(red: 0.90, green: 0.93, blue: 0.87))
        )
        .overlay(alignment: .topTrailing) {
            Image(systemName: "leaf")
                .font(.system(size: 54, weight: .ultraLight))
                .foregroundStyle(Color(red: 0.33, green: 0.45, blue: 0.32).opacity(0.25))
                .padding(24)
                .accessibilityHidden(true)
        }
    }

    private func editButton(_ question: V2ExplorationQuestion) -> some View {
        Button {
            editorRequest = EditorRequest(
                questionID: question.id,
                document: V2TaskDocumentContent.join(title: question.title, note: question.note),
                expectedUpdatedAt: question.updatedAt
            )
        } label: {
            Text("编辑问题")
                .font(V2Theme.TypeRole.labelLarge)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(V2Theme.ColorRole.onPrimaryContainer)
        .accessibilityIdentifier("exploration.edit")
    }

    @ViewBuilder
    private func treeAction(_ question: V2ExplorationQuestion) -> some View {
        if !V2PluginStore.shared.enabled("tasks") {
            Text("在功能与插件中开启「任务」后，即可使用成长树。")
                .foregroundStyle(V2Theme.ColorRole.textSecondary)
        } else if let rootID = question.treeRootID {
            if let task = store.engine.snapshot.tasks.first(where: { $0.id == rootID && $0.status != .archived }) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("成长树").font(V2Theme.TypeRole.titleMedium)
                            Text(task.title).font(V2Theme.TypeRole.bodySmall).foregroundStyle(V2Theme.ColorRole.textSecondary)
                        }
                        Spacer()
                        Button {
                            openTree(rootID)
                        } label: {
                            Label("查看成长树", systemImage: "arrow.up.right")
                                .font(V2Theme.TypeRole.labelMedium)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(red: 0.21, green: 0.40, blue: 0.30))
                        .accessibilityIdentifier("exploration.viewTree")
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("关联的成长树暂时无法打开")
                        .font(V2Theme.TypeRole.titleMedium)
                    Text("关联的成长树尚未同步到这台设备，或已归档。问题和想法仍可编辑。")
                        .font(V2Theme.TypeRole.bodyMedium)
                        .foregroundStyle(V2Theme.ColorRole.textSecondary)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(V2Theme.ColorRole.surfaceMuted, in: RoundedRectangle(cornerRadius: 14))
                .accessibilityIdentifier("exploration.treeUnavailable")
            }
        } else {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("成长树").font(V2Theme.TypeRole.titleMedium)
                    Text("准备好深入时，把问题拆成六件可以尝试的小事。")
                        .font(V2Theme.TypeRole.bodyMedium)
                        .foregroundStyle(V2Theme.ColorRole.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                let pending = store.explorationSnapshot.pendingConversions.first { $0.questionID == question.id }
                Button {
                    if let pending {
                        conversionIssue = createTree(questionID: question.id, title: pending.treeTitle, seeds: pending.seeds)
                    } else {
                        treeRequest = TreeRequest(questionID: question.id, title: question.title,
                                                  suggestedSeeds: Array(repeating: "", count: 6))
                    }
                } label: {
                    Text(pending == nil ? "转为成长树" : "继续建树")
                        .font(V2Theme.TypeRole.labelMedium)
                        .frame(minHeight: 44)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.21, green: 0.40, blue: 0.30))
                .accessibilityIdentifier("exploration.grow")
            }
        }
    }

    private func saveQuestion(id: String?, document: String, expectedUpdatedAt: Date?) -> String? {
        do {
            let savedID = try store.saveExplorationQuestion(id: id, document: document,
                expectedUpdatedAt: expectedUpdatedAt)
            selectedID = savedID
            if id == nil {
                searchText = ""
                filter = .all
                #if os(iOS)
                path.append(savedID)
                #endif
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func createTree(questionID: String, title: String, seeds: [String]) -> String? {
        do {
            _ = try store.growExplorationQuestion(id: questionID, treeTitle: title, seeds: seeds)
            filter = .tree
            selectedID = questionID
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private enum Filter: String, CaseIterable, Identifiable {
        case all, open, tree
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: "全部"
            case .open: "待探索"
            case .tree: "已成树"
            }
        }
    }

    private struct EditorRequest: Identifiable {
        let id = UUID()
        let questionID: String?
        let document: String
        var noteForTitle: String? = nil
        var expectedUpdatedAt: Date? = nil
    }

    private struct TreeRequest: Identifiable {
        let id = UUID()
        let questionID: String
        let title: String
        let suggestedSeeds: [String]
    }
}

private struct ExplorationCompass: View {
    var body: some View {
        Canvas { context, size in
            let contourOrigin = CGPoint(x: size.width * 0.94, y: size.height * 0.30)
            let contourColor = Color(red: 0.36, green: 0.48, blue: 0.34).opacity(0.20)
            for index in 0..<17 {
                var contour = Path()
                let baseRadius = CGFloat(13 + index * 3)
                for sample in 0...120 {
                    let angle = Double(sample) / 120 * .pi * 2
                    let radius = baseRadius
                        + CGFloat(sin(angle * 3 + 0.3)) * 2
                        + CGFloat(cos(angle * 2 + Double(index) * 0.1)) * 3
                    let point = CGPoint(
                        x: contourOrigin.x + CGFloat(cos(angle)) * radius * 1.22,
                        y: contourOrigin.y + CGFloat(sin(angle)) * radius * 0.86
                    )
                    if sample == 0 { contour.move(to: point) }
                    else { contour.addLine(to: point) }
                }
                contour.closeSubpath()
                context.stroke(contour, with: .color(contourColor), lineWidth: 0.7)
            }

            let center = CGPoint(x: size.width * 0.83, y: size.height * 0.55)
            let radius = min(size.height * 0.27, 14)
            let compassColor = Color(red: 0.31, green: 0.44, blue: 0.31)
            let circle = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                width: radius * 2, height: radius * 2))
            context.stroke(circle, with: .color(compassColor.opacity(0.65)), lineWidth: 0.8)

            let direction = CGFloat.pi / 6
            let tip = CGPoint(x: center.x + sin(direction) * radius * 1.24,
                              y: center.y - cos(direction) * radius * 1.24)
            let base = CGPoint(x: center.x - sin(direction) * radius * 0.12,
                               y: center.y + cos(direction) * radius * 0.12)
            let side = CGPoint(x: cos(direction) * radius * 0.24,
                               y: sin(direction) * radius * 0.24)
            var needle = Path()
            needle.move(to: tip)
            needle.addLine(to: CGPoint(x: base.x - side.x, y: base.y - side.y))
            needle.addLine(to: CGPoint(x: base.x + side.x, y: base.y + side.y))
            needle.closeSubpath()
            context.fill(needle, with: .color(compassColor))
            var stem = Path()
            stem.move(to: base)
            stem.addLine(to: CGPoint(x: center.x - sin(direction) * radius * 1.1,
                                     y: center.y + cos(direction) * radius * 1.1))
            context.stroke(stem, with: .color(compassColor.opacity(0.65)), lineWidth: 1)
        }
    }
}

private struct QuestionDocumentSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var document: String
    @State private var issue: String?
    let isNew: Bool
    let questionTitle: String?
    let onSave: (String) -> String?

    init(document: String, isNew: Bool, questionTitle: String?, onSave: @escaping (String) -> String?) {
        _document = State(initialValue: document)
        self.isNew = isNew
        self.questionTitle = questionTitle
        self.onSave = onSave
    }

    private var canSave: Bool {
        questionTitle == nil ? !V2TaskDocumentContent.split(document).title.isEmpty : !document.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text(questionTitle ?? "第一段写下问题，后面的段落可以补充想法和线索。")
                    .font(V2Theme.TypeRole.bodyMedium)
                    .foregroundStyle(V2Theme.ColorRole.textSecondary)
                ZStack(alignment: .topLeading) {
                    if document.isEmpty {
                        Text(questionTitle == nil ? "我想弄明白什么？\n\n补充一些想法……" : "补充一些想法或线索……")
                            .foregroundStyle(V2Theme.ColorRole.textTertiary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $document)
                        .font(V2Theme.TypeRole.bodyMedium)
                        .scrollContentBackground(.hidden)
                        .accessibilityIdentifier("exploration.editor.document")
                }
                .padding(12)
                .background(V2Theme.ColorRole.surface, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(V2Theme.ColorRole.outline, lineWidth: 1))
                .frame(minHeight: 250)
                if let issue {
                    Text(issue).font(V2Theme.TypeRole.bodySmall).foregroundStyle(V2Theme.ColorRole.destructive)
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            .frame(maxWidth: 720, maxHeight: .infinity, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(V2Theme.ColorRole.canvas)
            .navigationTitle(questionTitle != nil ? "补充想法" : (isNew ? "记一个问题" : "编辑问题"))
            .v2InlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .accessibilityIdentifier("exploration.editor.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard canSave else { return }
                        if let message = onSave(document) { issue = message }
                        else { dismiss() }
                    }
                    .disabled(!canSave)
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityIdentifier("exploration.editor.save")
                }
            }
        }
        .frame(minWidth: 360, minHeight: 370)
        #if os(iOS)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
    }
}

private struct QuestionTreeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var seeds: [String]
    @State private var issue: String?
    let onCreate: (String, [String]) -> String?

    init(title: String, suggestedSeeds: [String], onCreate: @escaping (String, [String]) -> String?) {
        _title = State(initialValue: title)
        _seeds = State(initialValue: Array(suggestedSeeds.prefix(6)) + Array(repeating: "", count: max(0, 6 - suggestedSeeds.count)))
        self.onCreate = onCreate
    }

    private var canCreate: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && seeds.count == 6
            && seeds.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("树名").font(V2Theme.TypeRole.labelMedium)
                        TextField("你想学会什么？", text: $title)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("exploration.tree.title")
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("最初六项").font(V2Theme.TypeRole.titleMedium)
                        Text("先把六件可以尝试的小事定下来，之后还可以继续长出分支。")
                            .font(V2Theme.TypeRole.bodySmall)
                            .foregroundStyle(V2Theme.ColorRole.textSecondary)
                    }
                    ForEach(0..<6, id: \.self) { index in
                        HStack(alignment: .top, spacing: 12) {
                            Text(String(format: "%02d", index + 1))
                                .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(Color(red: 0.21, green: 0.40, blue: 0.30))
                                .frame(width: 32, height: 44, alignment: .center)
                            TextField("写一件可以尝试的小事", text: $seeds[index], axis: .vertical)
                                .lineLimit(1...3)
                                .textFieldStyle(.roundedBorder)
                                .accessibilityIdentifier("exploration.tree.seed.\(index + 1)")
                        }
                    }
                    if let issue {
                        Text(issue).font(V2Theme.TypeRole.bodySmall).foregroundStyle(V2Theme.ColorRole.destructive)
                    }
                }
                .padding(20)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .background(V2Theme.ColorRole.canvas)
            .navigationTitle("转为成长树")
            .v2InlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .accessibilityIdentifier("exploration.tree.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") {
                        if let message = onCreate(title, seeds) { issue = message }
                        else { dismiss() }
                    }
                    .disabled(!canCreate)
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityIdentifier("exploration.tree.create")
                }
            }
        }
        .frame(minWidth: 360, minHeight: 500)
        #if os(iOS)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
    }
}
