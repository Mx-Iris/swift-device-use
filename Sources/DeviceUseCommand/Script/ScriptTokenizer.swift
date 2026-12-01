/// Splits a line of a `run` script into words, the way a POSIX shell would before it runs a command, but
/// without any expansion: no variables, globs, command substitution or line continuation.
enum ScriptTokenizer {
    struct Failure: Error, Equatable {
        var message: String
    }

    private enum QuoteState {
        case unquoted
        case singleQuoted
        case doubleQuoted
    }

    /// Splits one script line into words.
    ///
    /// - Spaces and tabs separate words.
    /// - Single quotes keep everything up to the next single quote.
    /// - Inside double quotes, `\"` and `\\` stand for `"` and `\`; any other backslash is kept as it is.
    /// - Outside quotes, a backslash keeps the next character as part of the word.
    /// - An unquoted `#` at the start of a word comments out the rest of the line.
    /// - Adjacent quoted and unquoted pieces form one word, and `""` is an empty word.
    static func words(in line: Substring) throws(Failure) -> [String] {
        var words: [String] = []
        var currentWord = ""
        var hasStartedWord = false
        var quoteState = QuoteState.unquoted
        var isEscapingNextCharacter = false

        scanning: for character in line {
            switch quoteState {
            case .singleQuoted:
                if character == "'" {
                    quoteState = .unquoted
                } else {
                    currentWord.append(character)
                }
            case .doubleQuoted:
                if isEscapingNextCharacter {
                    if character != "\"" && character != "\\" {
                        currentWord.append("\\")
                    }
                    currentWord.append(character)
                    isEscapingNextCharacter = false
                } else if character == "\\" {
                    isEscapingNextCharacter = true
                } else if character == "\"" {
                    quoteState = .unquoted
                } else {
                    currentWord.append(character)
                }
            case .unquoted:
                if isEscapingNextCharacter {
                    currentWord.append(character)
                    isEscapingNextCharacter = false
                } else if character == " " || character == "\t" {
                    if hasStartedWord {
                        words.append(currentWord)
                        currentWord = ""
                        hasStartedWord = false
                    }
                } else if character == "#" && !hasStartedWord {
                    break scanning
                } else {
                    hasStartedWord = true
                    switch character {
                    case "'": quoteState = .singleQuoted
                    case "\"": quoteState = .doubleQuoted
                    case "\\": isEscapingNextCharacter = true
                    default: currentWord.append(character)
                    }
                }
            }
        }

        switch quoteState {
        case .singleQuoted:
            throw Failure(message: "unterminated single quote")
        case .doubleQuoted:
            throw Failure(message: "unterminated double quote")
        case .unquoted:
            if isEscapingNextCharacter {
                throw Failure(message: "backslash at the end of the line")
            }
        }
        if hasStartedWord {
            words.append(currentWord)
        }
        return words
    }
}
