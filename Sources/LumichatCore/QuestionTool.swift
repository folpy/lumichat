import Foundation

/// Dotaz modelu uživateli během běhu. Jádro nezná UI – zeptání řeší closure
/// dodaná aplikací (zobrazí kartu a počká na odpověď). Nil = přeskočeno/zrušeno.
public struct QuestionRequest: Sendable, Equatable {
    public var question: String
    public var options: [String]

    public init(question: String, options: [String] = []) {
        self.question = question
        self.options = options
    }
}

public actor QuestionToolExecutor: ToolExecuting {
    public nonisolated static let toolName = "ask_question"
    public nonisolated static var toolCount: Int { 1 }

    private let ask: @Sendable (QuestionRequest) async -> String?

    public init(ask: @escaping @Sendable (QuestionRequest) async -> String?) {
        self.ask = ask
    }

    public func availableTools() async -> [ChatToolDefinition] {
        [
            ChatToolDefinition(
                name: Self.toolName,
                description: "Položí uživateli otázku přímo v aplikaci a POČKÁ na jeho odpověď (běh se zastaví, dokud uživatel neodpoví nebo otázku nepřeskočí). Použij, když ti k dalšímu postupu chybí zásadní informace nebo rozhodnutí, které za uživatele nemůžeš udělat sám. Nepoužívej pro věci, které zvládneš zjistit nebo rozhodnout sám. Volitelně nabídni možnosti (options – max. 8 krátkých odpovědí); uživatel klikne na jednu, nebo napíše vlastní odpověď.",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "question": .object([
                            "type": .string("string"),
                            "description": .string("Otázka pro uživatele, jasná a konkrétní, ideálně na jeden řádek."),
                        ]),
                        "options": .object([
                            "type": .string("array"),
                            "items": .object(["type": .string("string")]),
                            "description": .string("Volitelný seznam krátkých možných odpovědí k výběru (max. 8)."),
                        ]),
                    ]),
                    "required": .array([.string("question")]),
                ])
            ),
        ]
    }

    public func execute(_ call: ToolCall) async throws -> ToolResult {
        let args = JSONValue(jsonString: call.arguments) ?? .object([:])
        guard let rawQuestion = args["question"]?.stringValue,
              !rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPError.toolError("ask_question: chybí question.")
        }
        let question = String(rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))

        var seen: Set<String> = []
        var options: [String] = []
        for raw in args["options"]?.arrayValue?.compactMap(\.stringValue) ?? [] {
            let option = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !option.isEmpty, seen.insert(option).inserted else { continue }
            options.append(String(option.prefix(200)))
            if options.count >= 8 { break }
        }

        guard let answer = await ask(QuestionRequest(question: question, options: options)),
              !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .textOnly("Uživatel na otázku neodpověděl (přeskočil ji). Pokračuj bez odpovědi, nebo se případně zeptej jinak v běžné textové zprávě.")
        }
        return .textOnly("Odpověď uživatele na otázku „\(question)“:\n\(answer.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
}
