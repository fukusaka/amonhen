import AmonhenKit
import Foundation
import Testing
@testable import AmonHen

@MainActor
struct RepositoryProgramsTests {
    /// 見えない文字で、確認のシートに出す中身を隠せない。
    @Test func showsHiddenCharacters() {
        #expect(ProgramsSheet.visible("a\u{202E}b\u{1B}[8mc") == "a\\u{202e}b\\u{1b}[8mc")
        #expect(ProgramsSheet.visible("echo 見る\n\tx") == "echo 見る\n\tx")
    }

    @Test func placesAreShownFromTheRepository() {
        #expect(ProgramsSheet.place("/r/app/.git/config", workdir: "/r/app") == ".git/config")
        #expect(ProgramsSheet.place("/r/app2/.git/config", workdir: "/r/app") == "/r/app2/.git/config")
        #expect(ProgramsSheet.place("/r/app/.git/config", workdir: nil) == "/r/app/.git/config")
    }
}
