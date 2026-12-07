import Foundation

extension Error {
    /// True when the server's language filter (`reject_objectionable_text`)
    /// refused the text.
    var isObjectionableContent: Bool { "\(self)".contains("objectionable content") }

    /// What to show the person: a "please rephrase" for filtered text,
    /// otherwise the error's own description.
    var userMessage: String {
        if isObjectionableContent {
            return String(localized: "That text contains language that isn't allowed on Nomad. Please rephrase it.")
        }
        return localizedDescription
    }
}
