import ApplicationCore
import Foundation
import Testing
@testable import AreaChain

@Suite(.serialized, .tags(.backgroundWindow)) @MainActor
struct CoreCommandCatalogTests {
    @Test func disclosureUsesTheActualDeclarationAliasesAndRegistryIdentity() throws {
        let registry = ActionRegistry(historyStore: .inMemory(), registerBuiltins: false)
        let action = GuideCatalogFixtureAction()
        registry.register(action)
        let chinese = Locale(identifier: "zh-Hans")
        let entry = try #require(CoreCommandCatalog.entries(registry: registry, locale: chinese, input: "").first)
        #expect(entry.prefix == "/example" && entry.aliases == ["/sample"])
        #expect(entry.synopsis == "/example <first|last> [--at <text> …]")
        #expect(entry.title == "示例" && entry.category == .settings && entry.isCurrent(in: registry))
        let alias = try #require(CoreCommandCatalog.entries(registry: registry, locale: chinese, input: "/sam").first)
        #expect(alias.prefix == "/sample" && alias.registration == action.registration)
        #expect(CoreCommandCatalog.entries(registry: .init(historyStore: .inMemory(), registerBuiltins: false),
            locale: chinese, input: "").isEmpty)
        registry.unregister(action.id)
        registry.register(GuideCatalogFixtureAction())
        #expect(!entry.isCurrent(in: registry))
    }

    @Test func dismissingAnOldHelpSurfacePreservesTheNewHelpAndInput() throws {
        let buffer = CoreCommandBuffer()
        buffer.text = "/"
        buffer.presentCommandHelp()
        let old = try #require(buffer.commandHelp)
        buffer.closeCommandHelp(old)
        buffer.presentCommandHelp()
        let current = try #require(buffer.commandHelp)
        buffer.closeCommandHelp(old)
        #expect(current != old && buffer.commandHelp == current)
        #expect(buffer.text == "/")
    }

    @Test func prefillChangesTheInputGenerationWithoutNotifyingBusinessObservers() {
        let buffer = CoreCommandBuffer()
        var changes: [String] = []
        buffer.onChange = { changes.append($0) }
        let old = buffer.capture(buffer.text)
        buffer.prefillCommand("/example ")
        #expect(buffer.text == "/example " && !buffer.matches(old))
        #expect(changes.isEmpty)
        buffer.text = "/example first"
        #expect(changes == ["/example first"])
    }
}

@MainActor private final class GuideCatalogFixtureAction: BaseAction, CoreCommandAction {
    let registration = CommandRegistration(contract: .init(id: "fixture.guide", version: 1),
        syntax: .init(paths: [["example"], ["sample"]], parameters: [
            .init(key: "position", type: .choice(["first", "last"]), required: true, positional: true),
            .init(key: "at", type: .text, multiple: true),
        ], input: .none, output: .none))

    init() {
        super.init(id: "fixture.guide", englishTitle: "Example", chineseTitle: "示例",
            commandNames: ["legacy-only-name"], category: .settings, recordsUndo: false)
    }

    func performCommand(_ step: BoundCommandStep, source: String) throws -> CoreCommandResult {
        Issue.record("Discovery must not execute a command")
        return .init(success: false, messageKey: "core.tasks.invalid")
    }
}
