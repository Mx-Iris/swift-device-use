import Testing
@testable import DeviceInputCommand

@Suite("Script tokenizer")
struct ScriptTokenizerTests {
    private func words(_ line: String) throws(ScriptTokenizer.Failure) -> [String] {
        try ScriptTokenizer.words(in: Substring(line))
    }

    private func failure(_ line: String) -> ScriptTokenizer.Failure? {
        do {
            _ = try words(line)
            return nil
        } catch {
            return error
        }
    }

    @Test("spaces and tabs separate words; leading and trailing blanks are ignored")
    func blanksSeparateWords() throws {
        #expect(try words("tap  509\t818") == ["tap", "509", "818"])
        #expect(try words("  \tkey return  ") == ["key", "return"])
        #expect(try words("   ") == [])
    }

    @Test("quoted text stays one word")
    func quotedTextStaysOneWord() throws {
        #expect(try words(#"type "San Francisco""#) == ["type", "San Francisco"])
        #expect(try words(#"paste 'say "hi"'"#) == ["paste", #"say "hi""#])
        #expect(try words(#"type "a 'b'""#) == ["type", "a 'b'"])
    }

    @Test(#"inside double quotes only \" and \\ are escapes"#)
    func doubleQuotesEscapeOnlyQuoteAndBackslash() throws {
        #expect(try words(#"type "she said \"hi\" \\ ok""#) == ["type", #"she said "hi" \ ok"#])
        #expect(try words(#"type "a\nb""#) == ["type", #"a\nb"#])
    }

    @Test("single quotes keep backslashes")
    func singleQuotesKeepBackslashes() throws {
        #expect(try words(#"type 'C:\temp\'"#) == ["type", #"C:\temp\"#])
    }

    @Test("adjacent quoted and unquoted pieces form one word")
    func adjacentPiecesFormOneWord() throws {
        #expect(try words(#"type ab"c d"'e'"#) == ["type", "abc de"])
    }

    @Test("empty quotes make an empty word")
    func emptyQuotesMakeAnEmptyWord() throws {
        #expect(try words(#"type """#) == ["type", ""])
        #expect(try words("type ''") == ["type", ""])
    }

    @Test("a backslash outside quotes keeps the next character")
    func backslashOutsideQuotesKeepsTheNextCharacter() throws {
        #expect(try words(#"type hello\ world"#) == ["type", "hello world"])
        #expect(try words(##"type \#tag \"quoted\""##) == ["type", "#tag", #""quoted""#])
    }

    @Test("an unquoted # at the start of a word comments out the rest of the line")
    func unquotedHashAtWordStartCommentsOutTheRest() throws {
        #expect(try words("tap 1 2 # the search field") == ["tap", "1", "2"])
        #expect(try words("# a whole-line comment") == [])
        #expect(try words("type a#b") == ["type", "a#b"])
        #expect(try words(##"type "#tag""##) == ["type", "#tag"])
        #expect(try words("type 'unterminated # still quoted'") == ["type", "unterminated # still quoted"])
    }

    @Test("an unterminated quote or a trailing backslash is a syntax error")
    func unterminatedQuoteIsASyntaxError() {
        #expect(failure(#"type "abc"#) == ScriptTokenizer.Failure(message: "unterminated double quote"))
        #expect(failure(#"type "abc\""#) == ScriptTokenizer.Failure(message: "unterminated double quote"))
        #expect(failure("type 'abc") == ScriptTokenizer.Failure(message: "unterminated single quote"))
        #expect(failure(#"type abc\"#) == ScriptTokenizer.Failure(message: "backslash at the end of the line"))
    }
}
