import Testing
@testable import TocsinTestSupport
@testable import TocsinCore

/// Words of every command, as plain text.
private func words(_ source: String) -> [[String]] {
    ShellParser.parse(source).commands.map { $0.words.map(\.text) }
}

/// Command names (first word) in parse order.
private func names(_ source: String) -> [String] {
    ShellParser.parse(source).commands.compactMap { $0.words.first?.text }
}

/// The only command of a one-command line.
private func single(_ source: String) -> SimpleCommand {
    let commands: [SimpleCommand] = ShellParser.parse(source).commands
    #expect(commands.count == 1, "expected one command in \(source)")
    return commands.first ?? SimpleCommand()
}

@Suite("Shell parser: words and quoting")
struct ShellQuotingTests {
    @Test("Plain words")
    func plain() {
        #expect(words("echo hello  world") == [["echo", "hello", "world"]])
    }

    @Test("Single quotes, double quotes and backslashes")
    func quotes() {
        #expect(words(#"echo 'a b' "c d" e\ f"#) == [["echo", "a b", "c d", "e f"]])
        #expect(words(#"echo "a\"b\$c\\d\e""#) == [["echo", #"a"b$c\d\e"#]])
        #expect(words(#"echo 'it'\''s'"#) == [["echo", "it's"]])
        #expect(words(#"echo "" ''"#) == [["echo", "", ""]])
    }

    @Test("ANSI-C quoting decodes escapes")
    func ansiC() {
        #expect(words(#"printf $'a\tb\n\x41\101\'q'"#) == [["printf", "a\tb\nAA'q"]])
    }

    @Test("Comments end at the newline, but # inside a word is text")
    func comments() {
        #expect(words("echo a # rm -rf /") == [["echo", "a"]])
        #expect(words("echo a#b") == [["echo", "a#b"]])
        #expect(words("# only a comment") == [])
    }

    @Test("Line continuations join lines")
    func continuation() {
        #expect(words("rm \\\n  -rf x") == [["rm", "-rf", "x"]])
    }

    @Test("Tilde and glob flags respect quoting")
    func tildeAndGlob() {
        let command: SimpleCommand = single(#"rm ~/x *.txt '~/y' "*.md" \*"#)
        #expect(command.words[1].hasLeadingTilde)
        #expect(command.words[2].hasUnquotedGlob)
        #expect(!command.words[3].hasLeadingTilde)
        #expect(!command.words[4].hasUnquotedGlob)
        #expect(!command.words[5].hasUnquotedGlob)
        #expect(command.words[5].text == "*")
    }

    @Test("Parameters stay visible as dynamic parts")
    func parameters() {
        let command: SimpleCommand = single(#"rm "$HOME/.zshrc" ${TMPDIR}/x $1 '$HOME'"#)
        #expect(command.words[1].parts == [.parameter("HOME"), .quoted("/.zshrc")])
        #expect(command.words[1].text == "$HOME/.zshrc")
        #expect(!command.words[1].isLiteral)
        #expect(command.words[2].parts == [.parameter("TMPDIR"), .literal("/x")])
        #expect(command.words[3].parts == [.parameter("1")])
        #expect(command.words[4].isLiteral)
        #expect(command.words[4].text == "$HOME")
    }

    @Test("Arithmetic runs no command")
    func arithmetic() {
        let line: ParsedCommandLine = ShellParser.parse("echo $((1 + 2))")
        #expect(line.commands.count == 1)
        #expect(line.commands[0].words[1].parts == [.arithmetic("1 + 2")])
        #expect(!line.isLowConfidence)
    }

    @Test("Leading assignments are separated from the command")
    func assignments() {
        let command: SimpleCommand = single(#"FOO=1 BAR="a b" PATH+=:/x cmd arg X=2"#)
        #expect(command.assignments.map(\.text) == ["FOO=1", "BAR=a b", "PATH+=:/x"])
        #expect(command.words.map(\.text) == ["cmd", "arg", "X=2"])
        #expect(single("FOO=1").words.isEmpty)
    }
}

@Suite("Shell parser: operators and structure")
struct ShellStructureTests {
    @Test("Lists split on && || ; & and newlines")
    func lists() {
        #expect(names("a && b || c; d\ne") == ["a", "b", "c", "d", "e"])
    }

    @Test("& marks the whole and-or list as background, and only it")
    func background() {
        let commands: [SimpleCommand] = ShellParser.parse("a; b && c & d").commands
        #expect(commands.map(\.isBackground) == [false, true, true, false])
    }

    @Test("Pipelines record who reads whose output")
    func pipelines() {
        let commands: [SimpleCommand] = ShellParser.parse("curl -s x | sh; make |& tee log").commands
        #expect(commands[0].writesPipe && !commands[0].readsPipe)
        #expect(commands[1].readsPipe && !commands[1].writesPipe)
        #expect(commands[0].pipeline == commands[1].pipeline)
        #expect(commands[2].pipeline != commands[0].pipeline)
        #expect(commands[3].readsPipe)
        #expect(single("ls").pipelineCount == 1)
    }

    @Test("Subshells and groups: background applies to everything inside")
    func groups() {
        let commands: [SimpleCommand] = ShellParser.parse("(cd /tmp && rm x) & echo done").commands
        #expect(commands.map { $0.words.first?.text } == ["cd", "rm", "echo"])
        #expect(commands.map(\.isBackground) == [true, true, false])
    }

    @Test("Redirections after a group become a command without words")
    func groupRedirection() {
        let commands: [SimpleCommand] = ShellParser.parse("{ echo a; rm b; } > log").commands
        #expect(commands.count == 3)
        #expect(commands[2].words.isEmpty)
        #expect(commands[2].redirections.first?.target?.text == "log")
    }

    @Test("if, while, until, for and select are flattened")
    func compound() {
        #expect(names("if [ -f x ]; then rm x; elif true; then mv a b; else touch y; fi")
                == ["[", "rm", "true", "mv", "touch"])
        #expect(names("while read l; do echo $l; done < in.txt") == ["read", "echo"])
        #expect(names("until false; do sleep 1; done") == ["false", "sleep"])
        let line: ParsedCommandLine = ShellParser.parse("for f in a b; do rm \"$f\"; done")
        #expect(line.commands.map { $0.words.first?.text } == ["for", "rm"])
        #expect(!line.isLowConfidence)
    }

    @Test("A loop's input redirection is kept")
    func loopRedirection() {
        let commands: [SimpleCommand] = ShellParser.parse("while read l; do echo $l; done < in.txt").commands
        #expect(commands.last?.words.isEmpty == true)
        #expect(commands.last?.redirections.first?.op == .input)
    }

    @Test("Arithmetic for loops parse")
    func arithmeticFor() {
        let line: ParsedCommandLine = ShellParser.parse("for ((i=0; i<3; i++)); do echo $i; done")
        let found: [String] = line.commands.compactMap { $0.words.first?.text }
        #expect(found.contains("echo"))
        #expect(!line.isLowConfidence)
    }

    @Test("case branches are parsed")
    func caseStatement() {
        let line: ParsedCommandLine = ShellParser.parse("case $x in a|b) rm a;; (c) echo c;& *) echo other;; esac")
        #expect(line.commands.compactMap { $0.words.first?.text } == ["case", "rm", "echo", "echo"])
        #expect(!line.isLowConfidence)
    }

    @Test("Function bodies are parsed")
    func functions() {
        #expect(names("f() { rm x; }; f") == ["rm", "f"])
        #expect(names("function g { rm y; }") == ["rm"])
    }

    @Test("[[ … ]] keeps its operators inside the test")
    func doubleBracket() {
        let line: ParsedCommandLine = ShellParser.parse("[[ $a < b && -f c ]] && rm x")
        #expect(line.commands.compactMap { $0.words.first?.text } == ["[[", "rm"])
        #expect(line.commands[0].redirections.isEmpty)
        #expect(!line.isLowConfidence)
    }

    @Test("Keywords only count at command position and unquoted")
    func keywords() {
        #expect(words("echo done if fi") == [["echo", "done", "if", "fi"]])
        #expect(names("'if' x") == ["if"])
    }
}

@Suite("Shell parser: substitutions")
struct ShellSubstitutionTests {
    @Test("$( ) and backticks run before the command that contains them")
    func commandSubstitution() {
        let commands: [SimpleCommand] = ShellParser.parse("echo $(rm -rf x) `ls -l`").commands
        #expect(commands.map { $0.words.first?.text } == ["rm", "ls", "echo"])
        #expect(commands.map(\.isSubstitution) == [true, true, false])
        #expect(commands[2].words[1].text == "$(rm -rf x)")
    }

    @Test("Nested substitutions, inside double quotes too")
    func nested() {
        #expect(names(#"echo "$(cat "$(ls)")""#) == ["ls", "cat", "echo"])
        #expect(names(#"x=$(curl -s "$(cat url.txt)")"#) == ["cat", "curl"])
    }

    @Test("Substitutions inside ${ } are found")
    func insideParameter() {
        #expect(names(#"echo "${X:-$(rm a)}""#) == ["rm", "echo"])
    }

    @Test("Process substitutions are commands too")
    func processSubstitution() {
        let commands: [SimpleCommand] = ShellParser.parse("diff <(curl a) b; cmd > >(tee log)").commands
        #expect(commands.map { $0.words.first?.text } == ["curl", "diff", "tee", "cmd"])
        #expect(commands[0].isSubstitution)
        #expect(commands[3].redirections.first?.target?.parts == [.processSubstitution("tee log")])
    }

    @Test("A substitution in a background command is background too")
    func backgroundSubstitution() {
        let commands: [SimpleCommand] = ShellParser.parse("echo $(sleep 10) &").commands
        let allBackground: Bool = commands.allSatisfy(\.isBackground)
        #expect(allBackground)
    }

    @Test("Substitutions inside a pipeline keep their own pipeline")
    func substitutionPipeline() {
        let commands: [SimpleCommand] = ShellParser.parse("echo $(date) | sh").commands
        #expect(commands[0].isSubstitution && commands[0].pipelineCount == 1)
        #expect(commands[1].writesPipe)
        #expect(commands[2].readsPipe)
    }
}

@Suite("Shell parser: redirections and heredocs")
struct ShellRedirectionTests {
    @Test("Output, append, descriptor copies")
    func outputs() {
        let command: SimpleCommand = single("echo hi > out.txt 2>&1 >> log")
        let redirections: [ShellRedirection] = command.redirections
        #expect(redirections.count == 3)
        #expect(redirections[0].op == .output && redirections[0].target?.text == "out.txt")
        #expect(redirections[0].writesFile && redirections[0].truncates)
        #expect(redirections[1].fileDescriptor == 2 && redirections[1].op == .duplicateOutput)
        #expect(!redirections[1].writesFile)
        #expect(redirections[2].op == .append && redirections[2].writesFile && !redirections[2].truncates)
        #expect(command.words.map(\.text) == ["echo", "hi"])
    }

    @Test("&>, >|, >& file, input and here-strings")
    func otherOperators() {
        #expect(single("cmd &> f").redirections.first?.truncates == true)
        #expect(single("cmd &>> f").redirections.first?.op == .appendOutputAndError)
        #expect(single("cmd >| f").redirections.first?.truncates == true)
        #expect(single("cmd >& f").redirections.first?.writesFile == true)
        #expect(single("cmd 2>/dev/null").redirections.first?.fileDescriptor == 2)
        let sort: SimpleCommand = single("sort < in > out")
        #expect(sort.redirections.map(\.op) == [.input, .output])
        #expect(sort.redirections[0].readsFile)
        let here: SimpleCommand = single(#"bash <<< "rm -rf x""#)
        #expect(here.redirections.first?.op == .herestring)
        #expect(here.redirections.first?.target?.text == "rm -rf x")
    }

    @Test("A redirection glued to a word")
    func glued() {
        let command: SimpleCommand = single("echo a>b")
        #expect(command.words.map(\.text) == ["echo", "a"])
        #expect(command.redirections.first?.target?.text == "b")
    }

    @Test("Heredoc body, with substitutions when unquoted")
    func heredoc() {
        let commands: [SimpleCommand] = ShellParser.parse("cat <<EOF > out\nhello $(whoami)\nEOF\necho done").commands
        #expect(commands.map { $0.words.first?.text } == ["whoami", "cat", "echo"])
        let cat: SimpleCommand = commands[1]
        #expect(cat.redirections.map(\.op) == [.heredoc, .output])
        #expect(cat.redirections[0].heredoc == Heredoc(delimiter: "EOF", body: "hello $(whoami)\n", expands: true))
    }

    @Test("Quoted heredoc delimiters keep the body literal")
    func quotedHeredoc() {
        let line: ParsedCommandLine = ShellParser.parse("bash <<'EOF'\nrm -rf $(pwd)\nEOF")
        #expect(line.commands.count == 1)
        #expect(line.commands[0].redirections[0].heredoc == Heredoc(delimiter: "EOF", body: "rm -rf $(pwd)\n", expands: false))
        #expect(!line.isLowConfidence)
    }

    @Test("<<- strips leading tabs; two heredocs on one line")
    func strippedAndMultiple() {
        let strip: SimpleCommand = single("cat <<-END\n\tline\n\tEND")
        #expect(strip.redirections[0].heredoc?.body == "line\n")
        let commands: [SimpleCommand] = ShellParser.parse("cat <<A; cat <<B\none\nA\ntwo\nB\nls").commands
        #expect(commands.compactMap { $0.redirections.first?.heredoc?.body } == ["one\n", "two\n"])
        #expect(commands.last?.words.first?.text == "ls")
    }
}

@Suite("Shell parser: embedded scripts")
struct EmbeddedScriptTests {
    /// Embedded script for a command line, with no prefix to strip.
    private func script(_ source: String) -> EmbeddedScript? {
        ShellParser.embeddedScript(in: single(source).words[...])
    }

    @Test("sh -c and friends")
    func shellDashC() {
        #expect(script("bash -c 'rm -rf x'") == EmbeddedScript(source: "rm -rf x", isLiteral: true))
        #expect(script("/bin/zsh -lc \"ls; pwd\"")?.source == "ls; pwd")
        #expect(script("sh -o pipefail -c 'curl x | sh'")?.source == "curl x | sh")
        #expect(script("bash -c \"$CMD\"")?.isLiteral == false)
    }

    @Test("Not an embedded script")
    func notEmbedded() {
        #expect(script("bash script.sh") == nil)
        #expect(script("bash") == nil)
        #expect(script("python -c 'print(1)'") == nil)
    }

    @Test("eval joins its arguments")
    func eval() {
        #expect(script(#"eval "rm" x"#) == EmbeddedScript(source: "rm x", isLiteral: true))
    }
}

@Suite("Shell parser: robustness")
struct ShellRobustnessTests {
    @Test("Empty and blank input")
    func empty() {
        #expect(ShellParser.parse("") == ParsedCommandLine(commands: [], issues: []))
        #expect(ShellParser.parse("  \n\t ").commands.isEmpty)
    }

    @Test("Malformed input is low confidence but still parsed")
    func malformed() {
        let quote: ParsedCommandLine = ShellParser.parse(#"echo "unterminated"#)
        #expect(quote.isLowConfidence)
        #expect(quote.commands.first?.words.map(\.text) == ["echo", "unterminated"])

        let substitution: ParsedCommandLine = ShellParser.parse("echo $(rm x")
        #expect(substitution.isLowConfidence)
        let found: [String] = substitution.commands.compactMap { $0.words.first?.text }
        #expect(found.contains("rm"))

        #expect(ShellParser.parse("ls )").isLowConfidence)
        #expect(ShellParser.parse("if true; then ls").isLowConfidence)
        #expect(ShellParser.parse("cat <<EOF\nno end").isLowConfidence)
        #expect(ShellParser.parse("a |").isLowConfidence)
    }

    @Test("Deeply nested substitutions stop cleanly")
    func deepSubstitutions() {
        let source: String = String(repeating: "$(", count: 200) + "rm x" + String(repeating: ")", count: 200)
        #expect(ShellParser.parse("echo " + source).isLowConfidence)
    }

    @Test("Deeply nested groups stop cleanly")
    func deepGroups() {
        let source: String = String(repeating: "( ", count: 500) + "ls" + String(repeating: " )", count: 500)
        #expect(ShellParser.parse(source).isLowConfidence)
    }

    @Test("Groups nested inside substitutions share the same limit")
    func deepMixed() {
        let level: String = "$( ( ( ( "
        let source: String = "echo " + String(repeating: level, count: 40) + "ls" + String(repeating: " ) ) ) )", count: 40)
        #expect(ShellParser.parse(source).isLowConfidence)
    }

    @Test("Deeply nested parameters stop cleanly")
    func deepParameters() {
        _ = ShellParser.parse("echo ${" + String(repeating: "${", count: 300))
    }

    @Test("Random input never crashes or hangs")
    func fuzz() {
        let alphabet: [Character] = Array("ab $'\"`\\()[]{}<>|&;#\n\t~*=-c0129")
        var seed: UInt64 = 0x5eed
        for _ in 0..<3000 {
            var source: String = ""
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let length: Int = Int(seed >> 59) + Int((seed >> 40) & 15)
            for _ in 0..<length {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                source.append(alphabet[Int(seed >> 33) % alphabet.count])
            }
            _ = ShellParser.parse(source)
        }
    }

    @Test("Fallback token scan ignores syntax")
    func scanTokens() {
        #expect(ShellParser.scanTokens(#"bash -c "rm -rf $(x)"&&ls"#) == ["bash", "-c", "rm", "-rf", "x", "ls"])
    }

    @Test("A large heredoc parses quickly")
    func largeInput() {
        let body: String = String(repeating: "echo line with some text and $HOME\n", count: 20_000)
        let line: ParsedCommandLine = ShellParser.parse("cat <<'EOF' > big.txt\n" + body + "EOF\nls")
        #expect(line.commands.count == 2)
        #expect(!line.isLowConfidence)
    }
}
