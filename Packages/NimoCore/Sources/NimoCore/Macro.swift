import Foundation

/// A recorded macro: what was typed and which editing commands ran, in order.
public struct Macro: Codable, Sendable, Equatable {
    public enum Step: Codable, Sendable, Equatable {
        /// Typed or pasted text.
        case insert(String)
        /// A text-view command from the keyboard (moveRight:, deleteBackward:, insertNewline:…).
        case command(String)
        /// A menu command sent to the editor, with the menu item's tag and represented object.
        case action(String, tag: Int, object: String?)
        /// Find Next / Previous with the find bar's text and options at the time.
        case find(query: String, caseSensitive: Bool, wholeWord: Bool, regex: Bool, forward: Bool)
    }

    public var name: String
    public var steps: [Step]

    public init(name: String = "", steps: [Step] = []) {
        self.name = name
        self.steps = steps
    }

    /// Adds a step, merging typed text into the previous typing step.
    public mutating func append(_ step: Step) {
        if case .insert(let more) = step, case .insert(let earlier)? = steps.last {
            steps[steps.count - 1] = .insert(earlier + more)
        } else {
            steps.append(step)
        }
    }

    public var isEmpty: Bool { steps.isEmpty }
}
