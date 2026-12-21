import SwiftHighlight

/// NativeTextGrammars are the highlighter's languages with its YAML grammar corrected: the library has no rule for
/// `|` and `>` blocks and opens a string at any apostrophe, so prose in frontmatter colors as strings and keys.
enum NativeTextGrammars {
    static func language(named name: String) -> Language {
        registry.language(named: name) ?? .plainText
    }

    private static let registry: LanguageRegistry = {
        let registry = LanguageRegistry.shared
        if var yaml = registry.grammars.first(where: { $0.id == "yaml" }) {
            correct(&yaml)
            _ = try? registry.register(yaml)
        }
        return registry
    }()

    private static func correct(_ yaml: inout Grammar) {
        let header = #"([|>][-+\d]*)\s*(#.*)?$"#
        // a quote opens a string only where a value starts
        let valueStart = #"(?<=^[\s-]{0,32}|[\[{,:]\s{0,8})"#
        let rules = (yaml.states["root"]?.rules ?? []).map { rule in
            guard rule.push != nil, let match = rule.match else { return rule }
            var rule = rule
            rule.match = valueStart + match
            return rule
        }
        yaml.states["root"] = GrammarState(rules: [
            .push(#"^( *)([^\s#-][^#]*?)\s*(:)\s+"# + header, "block",
                  captures: [2: .key, 3: .punctuation, 4: .keywordOperator, 5: .commentLine], delimiter: 1),
            .push(#"^( *)(-) ([^\s#][^#]*?)\s*(:)\s+"# + header, "itemBlock",
                  captures: [2: .listMarker, 3: .key, 4: .punctuation, 5: .keywordOperator, 6: .commentLine], delimiter: 1),
            .push(#"^( *)(-)\s+"# + header, "block",
                  captures: [2: .listMarker, 3: .keywordOperator, 4: .commentLine], delimiter: 1)
        ] + rules)
        // a block lasts while its lines are indented past its key, which in a list item starts two columns in
        yaml.states["block"] = GrammarState(rules: [.pop(#"^(?!\k |\s*$)"#)])
        yaml.states["itemBlock"] = GrammarState(rules: [.pop(#"^(?!\k   |\s*$)"#)])
    }
}
