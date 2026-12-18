import Testing
@testable import Ochi

@Suite("Code heuristic")
struct CodeHeuristicTests {
    static let code: [(name: String, source: String)] = [
        ("swift function", """
            func greet(name: String) -> String {
                guard !name.isEmpty else { return "hi" }
                return "Hello, \\(name)"
            }
            """),
        ("swift one-liner", "let x = items.filter { $0.isActive }.map(\\.id)"),
        ("swift import", "import Foundation"),
        ("swift properties", """
            struct Clip {
                let id: UUID
                var kind: ClipKind
                var text: String?
            }
            """),
        ("json inline", #"{"name": "notch", "version": 2, "deps": ["a", "b"]}"#),
        ("json block", """
            {
              "name": "notch",
              "version": 2
            }
            """),
        ("shell script", "cd /tmp\nrm -rf build\nswift build -c release"),
        ("shell one-liner", "git rebase -i main"),
        ("shell conditional", "if [ -f \"$1\" ]; then\n  echo found\nfi"),
        ("shebang", "#!/usr/bin/env bash\nset -euo pipefail\necho done"),
        ("typescript arrow", "export const sum = (a: number, b: number): number => a + b;"),
        ("jsx", "<Button onClick={() => setOpen(true)}>Save</Button>"),
        ("python function", """
            def fib(n):
                if n < 2:
                    return n
                return fib(n-1) + fib(n-2)
            """),
        ("python imports", "import os\nimport sys\nfrom pathlib import Path"),
        ("sql", "SELECT id, name FROM users WHERE created_at > now() ORDER BY id;"),
        ("sql short", "SELECT * FROM users;"),
        ("css", """
            .card {
              display: flex;
              padding: 12px 16px;
              border-radius: 8px;
            }
            """),
        ("scss", "$brand: #E0A32E;\n.btn { color: $brand; }"),
        ("yaml", "version: 2\njobs:\n  build:\n    docker:\n      - image: swift:6.0"),
        ("toml", "[package]\nname = \"notch\"\nversion = \"0.1.0\""),
        ("env file", "DATABASE_URL=postgres://localhost:5432/app\nREDIS_URL=redis://localhost:6379"),
        ("go", "func main() {\n\tfor i := 0; i < 10; i++ {\n\t\tfmt.Println(i)\n\t}\n}"),
        ("rust", """
            pub fn main() {
                let v: Vec<i32> = (0..10).collect();
                println!("{:?}", v);
            }
            """),
        ("ruby", "class User < ApplicationRecord\n  validates :email, presence: true\nend"),
        ("java", """
            public class Main {
                public static void main(String[] args) {
                    System.out.println("hi");
                }
            }
            """),
        ("kotlin one-liner", "val names = users.map { it.name }.sorted()"),
        ("html", #"<div class="row"><span id="a">hi</span></div>"#),
        ("objc import", "#import <Foundation/Foundation.h>"),
        ("dockerfile", "FROM swift:6.0\nWORKDIR /app\nCOPY . .\nRUN swift build -c release"),
        ("makefile", "build:\n\tswift build -c release\ntest:\n\tswift test"),
        ("graphql", "query User($id: ID!) {\n  user(id: $id) {\n    name\n  }\n}"),
        ("regex assignment", "const RE = /^[a-z0-9_-]{3,16}$/;"),
        ("unified diff", "--- a/x.swift\n+++ b/x.swift\n@@ -1,3 +1,3 @@\n-let a = 1\n+let a = 2")
    ]

    static let text: [(name: String, source: String)] = [
        ("one sentence", "Meet Sarah at three tomorrow near the office."),
        ("a paragraph", """
            The quarterly report shows that revenue grew by twelve percent, which is well \
            ahead of what anyone on the team expected going into the year.
            """),
        ("two sentences", "We shipped the feature yesterday. Nobody has complained yet, which is a good sign."),
        ("a single word", "hello"),
        ("prose about code", "I used the map() function to transform the array."),
        ("a markdown document", "# Title\n\nSome text here about the project and how it works.\n\n- one\n- two"),
        ("a hyphen list", "- milk\n- eggs\n- bread"),
        ("an asterisk list", "* Ship the release\n* Tell the team\n* Update the changelog"),
        ("a numbered list", "1. Open the settings\n2. Toggle the switch\n3. Restart the app"),
        ("a to-do note", "TODO:\n- fix the thing\n- ship it"),
        ("a postal address", "Alex Rivera\nMusterstrasse 12/4\n1010 Wien, Austria"),
        ("an email", "Hi team,\n\nJust a reminder that the retro is moved to Thursday at 10.\n\nThanks,\nA"),
        ("a signature block", "Alex Rivera\nSenior Engineer\nExample Systems"),
        ("a recipe", "Flour: 500g\nWater: 350g\nSalt: 10g\nYeast: 5g"),
        ("noted measurements", "Width = 144\nHeight = 122"),
        ("a schedule", "Standup at 9:30\nRetro at 14:00\nDemo at 16:00"),
        ("a csv-ish table", "Name, Role, Team\nAnna, Designer, Product\nBen, Engineer, Platform"),
        ("a short title", "For the record"),
        ("a name", "Alex Rivera"),
        ("a phone number", "+43 660 0000000"),
        ("a caps note", "IMPORTANT: bring your laptop"),
        ("a prose colon", "Note: we should ship this before the end of the week."),
        ("hashtags", "#swift #macos #clipboard"),
        ("a commit subject", "feat: migrate preferences view to localization keys"),
        ("a log sentence", "The build finished in 12 seconds with no warnings."),
        ("non-English prose", "Bitte denk daran, die Unterlagen bis Freitag einzureichen.")
    ]

    @Test("code is recognised", arguments: CodeHeuristicTests.code)
    func recognisesCode(sample: (name: String, source: String)) {
        let verdict = CodeHeuristic.verdict(for: sample.source)
        #expect(
            verdict.isCode,
            "\(sample.name) should be code — ratio \(verdict.codeLineRatio), prose \(verdict.proseLineCount)"
        )
    }

    @Test("text stays text", arguments: CodeHeuristicTests.text)
    func leavesTextAlone(sample: (name: String, source: String)) {
        let verdict = CodeHeuristic.verdict(for: sample.source)
        #expect(
            !verdict.isCode,
            "\(sample.name) should be text — ratio \(verdict.codeLineRatio), prose \(verdict.proseLineCount)"
        )
    }

    @Test func emptyAndBlankAreNotCode() {
        #expect(!CodeHeuristic.isCode(""))
        #expect(!CodeHeuristic.isCode("\n\n   \n"))
    }

    @Test func anythingPastTheCeilingIsText() {
        let huge = String(repeating: "let x = 1;\n", count: 5_000)
        #expect(huge.count > CodeHeuristic.maxLength)
        #expect(!CodeHeuristic.isCode(huge))
    }

    @Test func blankLinesDoNotCount() {
        let spaced = "func a() {\n\n}\n\n\nfunc b() {\n\n}"
        let verdict = CodeHeuristic.verdict(for: spaced)
        #expect(verdict.isCode)
        #expect(verdict.scannedLineCount == 4)
    }

    @Test func oneProseLineVetoesTheWholeClip() {
        let mixed = """
            func greet() {
                print("hi")
            }
            This is the function I was telling you about earlier.
            """
        let verdict = CodeHeuristic.verdict(for: mixed)
        #expect(!verdict.isCode)
        #expect(verdict.proseLineCount == 1)
        #expect(verdict.codeLineRatio > 0.5)
    }
}

@Suite("Self-declared languages")
struct DeclaredLanguageTests {
    @Test func unifiedDiffsAreRecognised() {
        #expect(CodeHeuristic.declaredLanguage("--- a/x.swift\n+++ b/x.swift\n@@ -1 +1 @@") == "diff")
        #expect(CodeHeuristic.declaredLanguage("diff --git a/x b/x\nindex 1..2 100644") == "diff")
        #expect(CodeHeuristic.declaredLanguage("@@ -1,3 +1,3 @@\n-a\n+b") == "diff")
    }

    @Test func shebangsNameTheirInterpreter() {
        #expect(CodeHeuristic.declaredLanguage("#!/bin/bash\necho hi") == "bash")
        #expect(CodeHeuristic.declaredLanguage("#!/usr/bin/env python3\nprint(1)") == "python")
        #expect(CodeHeuristic.declaredLanguage("#!/usr/bin/env node\nconsole.log(1)") == "javascript")
        #expect(CodeHeuristic.declaredLanguage("#!/usr/bin/env zsh") == "bash")
    }

    @Test func markupDeclarations() {
        #expect(CodeHeuristic.declaredLanguage("<?xml version=\"1.0\"?>") == "xml")
        #expect(CodeHeuristic.declaredLanguage("<!DOCTYPE html>\n<html>") == "xml")
    }

    @Test func everythingElseDefersToTheEngine() {
        #expect(CodeHeuristic.declaredLanguage("func greet() {}") == nil)
        #expect(CodeHeuristic.declaredLanguage("- milk\n- eggs") == nil)
        #expect(CodeHeuristic.declaredLanguage("") == nil)
        #expect(CodeHeuristic.declaredLanguage("--- and then she left") == nil)
    }
}
