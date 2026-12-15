import ChatCore
import Observation

/// One transcript's inspection choices, including rows currently paged out.
/// Only item identifiers and presentation choices live here.
@Observable
final class ChatActivityInspection {
    static let pageSize = 32

    enum Mode: Equatable { case all, failures }

    enum Scope {
        case run(ChatActivityGroup)
        case agent(String)
        case tool(String)

        func contains(_ anchor: Anchor) -> Bool {
            switch (self, anchor) {
            case (.run(let group), .tool(let id)): group.tools.contains { $0.id == id }
            case (.agent(let id), .agent(let anchorID)), (.tool(let id), .tool(let anchorID)): id == anchorID
            default: false
            }
        }

        func anchor(focusing toolID: String?) -> Anchor? {
            switch self {
            case .run(let group): (toolID ?? group.tools.first?.id).map(Anchor.tool)
            case .agent(let id): .agent(id)
            case .tool(let id): .tool(id)
            }
        }
    }

    enum Anchor: Equatable {
        case tool(String)
        case agent(String)
    }

    struct Choice: Equatable {
        var anchor: Anchor
        let mode: Mode
        var pageCount = 1

        var visibleLimit: Int { pageCount * ChatActivityInspection.pageSize }
    }

    private let capacity: Int
    private var choices: [Choice] = []
    private var focused: Anchor?

    init(capacity: Int = 64) { self.capacity = capacity }

    func choice(in scope: Scope) -> Choice? {
        if let focused, scope.contains(focused),
           let choice = choices.last(where: { $0.anchor == focused }) {
            return choice
        }
        return choices.last { scope.contains($0.anchor) }
    }

    func open(_ scope: Scope, mode: Mode, focusing toolID: String? = nil) {
        let currentAnchor = toolID == nil ? choice(in: scope)?.anchor : nil
        guard let anchor = currentAnchor ?? scope.anchor(focusing: toolID) else { return }
        close(scope)
        choices.append(Choice(anchor: anchor, mode: mode))
        if choices.count > capacity { choices.removeFirst() }
    }

    func showMore(in scope: Scope) {
        guard let choice = choice(in: scope),
              let index = choices.lastIndex(where: { $0.anchor == choice.anchor }) else { return }
        choices[index].pageCount += 1
    }

    func close(_ scope: Scope) {
        choices.removeAll { scope.contains($0.anchor) }
        if let focused, scope.contains(focused) { self.focused = nil }
    }

    func focus(_ anchor: Anchor?, isFocused: Bool) {
        if isFocused { focused = anchor }
        else if focused == anchor { focused = nil }
    }

    func focusTool(_ id: String, in scope: Scope, isFocused: Bool) {
        let anchor = Anchor.tool(id)
        if isFocused, let choice = choice(in: scope), choice.anchor != anchor {
            choices.removeAll { $0.anchor == anchor }
            if let index = choices.lastIndex(where: { $0.anchor == choice.anchor }) {
                choices[index].anchor = anchor
            }
        }
        focus(anchor, isFocused: isFocused)
    }
}
