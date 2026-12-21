import AppKit
import SwiftUI

/// Keep the printed guide, full-text search and offline Help in sync.
struct GuideChapter: Identifiable {
    let id: Int
    let title: String
    let lines: [String]
    let searchable: String

    static func parse(_ source: String) -> [Self] {
        let sections = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n## ")
        return sections.dropFirst().enumerated().compactMap { index, content in
            let lines = content.components(separatedBy: "\n").map(\.clean).filter { !$0.isEmpty }
            guard let title = lines.first, lines.count > 1 else { return nil }
            return GuideChapter(
                id: index, title: title, lines: Array(lines.dropFirst()),
                searchable: content.replacingOccurrences(of: "\u{60}", with: ""))
        }
    }

    static func load(english: Bool) -> [Self] {
        guard let file = Bundle.main.url(forResource: english ? "Guide.en" : "Guide", withExtension: "md"),
            let data = try? String(contentsOf: file, encoding: .utf8)
        else { return [] }
        return parse(data)
    }

    func matches(_ search: String) -> Bool {
        search.split(whereSeparator: \.isWhitespace).allSatisfy { searchable.containsText(String($0)) }
    }
}

struct GuideBook: View {
    private let chapters: [GuideChapter]
    @Local private var query = ""
    @Local private var selected = 0
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Bool

    init() { chapters = GuideChapter.load(english: Language.english) }
    private var results: [GuideChapter] { chapters.filter { $0.matches(query) } }
    private var chapter: GuideChapter? { results.first { $0.id == selected } ?? results.first }
    private var width: CGFloat { min(892, (NSScreen.main?.visibleFrame.width ?? 1350) - 54) }
    private var height: CGFloat { min(632, (NSScreen.main?.visibleFrame.height ?? 790) - 96) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Mark(size: 28)
                Text(L("XTerm Pro 使用手册", "XTerm Pro User Guide")).font(.system(size: 17, weight: .semibold))
                Spacer()
                SearchBar(L("搜索使用手册", "Search this guide"), text: $query) { selected = results.first?.id ?? selected }
                    .frame(width: 242).focused($focus)
                Tool("xmark", L("关闭", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 18).frame(height: 60).background(Color.panel)
            Hairline()
            HStack(spacing: 0) {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 3) {
                            ForEach(results) { item in
                                let highlighted = chapter?.id == item.id
                                Button {
                                    selected = item.id
                                } label: {
                                    HStack(spacing: 10) {
                                        Text(String(format: "%02d", item.id + 1)).font(
                                            .system(size: 11, weight: .medium, design: .monospaced)
                                        ).foregroundStyle(highlighted ? Color.ice : Color.muted)
                                        Text(item.title).font(
                                            .system(size: 13, weight: highlighted ? .semibold : .regular)
                                        ).lineLimit(2).multilineTextAlignment(.leading)
                                        Spacer(minLength: 0)
                                    }.padding(.horizontal, 10).frame(minHeight: 35)
                                        .background(
                                            highlighted ? Color.selected : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 7)
                                        )
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).id(item.id)
                            }
                        }.padding(10)
                    }.onChange(of: chapter?.id) { _, key in if let key { scroll.scrollTo(key) } }
                }.frame(width: 206).background(Color.panel)
                Rectangle().fill(Color.line).frame(width: 1)
                if let chapter {
                    VStack(spacing: 0) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 13) {
                                Text(chapter.title).font(.system(size: 24, weight: .bold))
                                ForEach(chapter.lines.indices, id: \.self) { i in
                                    let line = chapter.lines[i]
                                    if line.hasPrefix("### ") {
                                        Text(String(line.dropFirst(4))).foregroundStyle(Color.ice).font(
                                            .system(size: 15, weight: .semibold)
                                        ).padding(.top, 5)
                                    } else {
                                        Text(render(line)).font(.system(size: 14)).lineSpacing(5).fixedSize(
                                            horizontal: false, vertical: true)
                                    }
                                }
                            }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(
                                .horizontal, 30
                            ).padding(.vertical, 25)
                        }.id(chapter.id)
                        Hairline()
                        footer(chapter)
                    }
                } else {
                    VStack(spacing: 14) {
                        Image(systemName: "book.closed").font(.system(size: 28)).foregroundStyle(Color.muted)
                        Text(
                            chapters.isEmpty
                                ? L("未找到内置手册，请使用完整的应用包。", "Guide missing. Open the packaged application.")
                                : L("没有匹配的章节", "No chapters match"))
                        if !query.isEmpty { Button(L("清除搜索", "Clear search")) { query = "" }.buttonStyle(IceButton()) }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }.frame(width: width, height: height).background(Color.canvas).foregroundStyle(Color.ink)
            .onAppear { focus = true }
    }

    private func footer(_ active: GuideChapter) -> some View {
        let list = results
        let position = list.firstIndex { $0.id == active.id } ?? 0
        return HStack(spacing: 12) {
            Text(L("第 \(position+1) / \(list.count) 节", "\(position+1) of \(list.count)")).foregroundStyle(Color.muted)
                .font(.caption)
            Spacer()
            Button(L("上一节", "Previous")) { if position > 0 { selected = list[position - 1].id } }.buttonStyle(
                IceButton(compact: true)
            ).disabled(position == 0)
            Button(L("下一节", "Next")) { if position + 1 < list.count { selected = list[position + 1].id } }.buttonStyle(
                IceButton(compact: true)
            ).disabled(position + 1 >= list.count)
        }.padding(.horizontal, 22).frame(height: 50)
    }

    private func render(_ line: String) -> AttributedString {
        var result =
            (try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(line)
        for term in query.split(whereSeparator: \.isWhitespace).prefix(8) {
            var start = result.startIndex
            while start < result.endIndex,
                let range = result[start...].range(of: String(term), options: .caseInsensitive),
                range.upperBound > start
            {
                result[range].backgroundColor = Color.selected
                result[range].foregroundColor = Color.ice
                start = range.upperBound
            }
        }
        return result
    }
}
