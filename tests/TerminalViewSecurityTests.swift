import Testing
import UIKit
@testable import SwiftTerm

@MainActor
struct TerminalViewSecurityTests {
    private func makeView() -> TerminalView {
        TerminalView(frame: CGRect(x: 0, y: 0, width: 390, height: 480))
    }

    private func hasImages(_ view: TerminalView) -> Bool {
        let lines = view.getTerminal().buffer.lines
        return (0..<lines.count).contains { (lines[$0].images?.count ?? 0) > 0 }
    }

    @Test func privacyIncludesDynamicColoursAndUIKitGeometry() {
        let view = makeView()
        let terminal = view.getTerminal()
        terminal.limitFingerprinting = true
        view.feed(text:"\u{1b}]21;selection_foreground=?;cursor_text=?;99=?\u{7}\u{1b}[16t")
        #expect(terminal.queryCounts.standardisedColours == 3)
        #expect(terminal.queryCounts.blockedPixels == 1)
        #expect(terminal.queryCounts.allowedColours == 0)
    }

    @Test func accessibleOutputFollowsTheViewport() {
        let view = makeView()
        view.feed(text:"hello 界\r\n\u{1b}[8msecret\u{1b}[28mvisible")
        #expect(view.accessibleViewportText == "hello 界\nvisible")
        view.feed(text:"\u{1b}[2J\u{1b}[Hnew")
        #expect(view.accessibleViewportText == "new")
        view.feed(text:String(repeating:"\r\nnext",count:80))
        view.contentOffset.y = max(0,view.contentSize.height - view.bounds.height)
        #expect(!view.accessibleViewportText.contains("new"))
        #expect(view.accessibleViewportText.contains("next"))
    }

    @Test func inlineImageLimitsAndRecovery() {
        let view = makeView()
        let terminal = view.getTerminal()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16), format: format)
        let png = renderer.pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        let sequence = "\u{1b}]1337;File=inline=1:\(png.base64EncodedString())\u{7}"
        let original = terminal.options.inlineImages
        terminal.options.inlineImages = InlineImageConfiguration(maximumPixelDimension: 8)
        view.feed(text: sequence)
        #expect(!hasImages(view))
        terminal.options.inlineImages = InlineImageConfiguration(maximumDecodedBytes: 0)
        view.feed(text: sequence)
        #expect(!hasImages(view))
        terminal.options.inlineImages = original
        view.feed(text: sequence)
        #expect(hasImages(view))
    }

    @Test func kittyDirectGraphicsWorkWithoutLocalMedia() {
        let view = makeView()
        let terminal = view.getTerminal()
        #expect(terminal.options.kittyGraphics.localMediaPolicy.isEmpty)
        let pixels = Data(repeating: 255, count: 16 * 16 * 4)
        view.feed(text: "\u{1b}_Ga=T,f=32,s=16,v=16,i=1;\(pixels.base64EncodedString())\u{1b}\\")
        #expect(hasImages(view))
    }

    @Test func searchSelectionSurvivesBatchingAndRejectsEvictedMatches() async throws {
        let view = makeView()
        let terminal = view.getTerminal()
        terminal.changeHistorySize(2000)
        view.feed(text: String(repeating: "row\r\n", count: 511))
        view.feed(text: String(repeating: "x", count: terminal.cols - 2) + "Go界42\r\n")
        view.feed(text: String(repeating: "tail\r\n", count: 560))
        let results = try await terminal.findIncrementally("go界42", limit: 1000)
        let match = try #require(results?.matches.first)
        #expect(view.revealSearchMatch(match))
        #expect(view.getSelection() == "Go界42")
        view.selectNone()
        let interrupted = try await terminal.findIncrementally("tail", caseSensitive: false, limit: 1000) {
            terminal.changeHistorySize(10)
        }
        #expect(interrupted == nil)
        #expect(!view.revealSearchMatch(match))
        #expect(view.getSelection() == nil)
    }

    @Test func liveSearchTracksOutputUntilSelection() async throws {
        let view = makeView()
        let terminal = view.getTerminal()
        terminal.changeHistorySize(1500)
        view.feed(text:String(repeating:"log\r\n",count:2000))
        var updates = 0
        let result = try await terminal.findIncrementally("update",caseSensitive:false,limit:1000,allowOutput:true) {
            updates += 1
            view.feed(text:"update\r\n")
        }
        let match = try #require(result?.matches.last)
        #expect(updates >= 2)
        #expect(result?.matches == terminal.find("update").matches)
        #expect(view.revealSearchMatch(match))
        #expect(view.getSelection() == "update")
    }

    @Test func interruptedSessionDropsCompositionAndModifiers() {
        let view = makeView()
        defer { view.updateUiClosed() }
        view.setMarkedText("待",selectedRange:NSRange(location:1,length:0))
        #expect(view.markedTextRange != nil)
        let repeatTimer = Timer(timeInterval:60,repeats:true) { _ in }
        view.keyRepeat = repeatTimer
        view.pendingAutoPeriodDeleteWasSpace = true
        view.metaModifier = true
        view.controlModifier = true
        view.cancelPendingInput()
        view.cancelPendingInput()
        #expect(!repeatTimer.isValid && view.keyRepeat == nil)
        #expect(!view.controlModifier && !view.metaModifier)
        #expect(!view.pendingAutoPeriodDeleteWasSpace)
        #expect(view.markedTextRange == nil && view.textInputStorage.isEmpty)
        view.unmarkText()
        view.insertText("a")
        #expect(view.textInputStorage == "a")
    }

    @Test func interruptedInputAndViewRemovalStopRepeatingWork() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 480))
        let view = makeView()
        window.addSubview(view)
        let cancelled = Timer(timeInterval: 60, repeats: true) { _ in }
        view.keyRepeat = cancelled
        view.pressesCancelled([], with: nil)
        #expect(!cancelled.isValid && view.keyRepeat == nil)

        let detached = Timer(timeInterval: 60, repeats: true) { _ in }
        view.keyRepeat = detached
        view.startSelectionTimer {}
        let first = try #require(view.panTask)
        view.startSelectionTimer {}
        let second = try #require(view.panTask)
        #expect(first.isCancelled)
        view.removeFromSuperview()
        #expect(second.isCancelled && view.panTask == nil)
        #expect(!detached.isValid && view.keyRepeat == nil)
    }

    @Test func displayLinkForwardsFramesWhileViewIsAlive() async throws {
        let view = makeView()
        defer { view.updateUiClosed() }
        view.pendingDisplay = true
        view.startDisplayUpdates()
        for _ in 0..<100 {
            if !view.pendingDisplay { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!view.pendingDisplay)
        view.suspendDisplayUpdates()
        #expect(view.link.isPaused)
    }

    @Test func terminalBuffersAreReleasedAfterClosingViews() async throws {
        final class Reference {
            weak var view: TerminalView?
            weak var terminal: Terminal?
        }
        let references = (0..<8).map { _ in Reference() }
        for reference in references {
            autoreleasepool {
                let view = makeView()
                reference.view = view
                reference.terminal = view.getTerminal()
                view.feed(text: String(repeating: "line with history\r\n", count: 600))
                _ = view.getTerminal().find("history", limit: 10)
            }
        }
        for _ in 0..<50 {
            if references.allSatisfy({ $0.view == nil && $0.terminal == nil }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(references.compactMap(\.view).isEmpty)
        #expect(references.compactMap(\.terminal).isEmpty)
    }

    @Test func remoteResizeKeepsDeviceGrid() {
        let view = makeView()
        let terminal = view.getTerminal()
        let cols = terminal.cols, rows = terminal.rows
        view.feed(text: "\u{1b}[8;24;80tOK")
        #expect(terminal.cols == cols && terminal.rows == rows)
        #expect(terminal.getCursorLocation().x == 2)
        #expect(view.windowCommand(source: terminal, command: .resizeTo(lines: 24)) == nil)
        #expect(view.windowCommand(source: terminal, command: .resizeTo(cols: 80, rows: 24)) == nil)
    }
}
