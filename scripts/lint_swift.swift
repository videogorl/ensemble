import Foundation
import SwiftParser
import SwiftSyntax

struct SwiftChange: Decodable {
    let path: String
    let source: String
    let previousSource: String
    let addedLines: [[Int]]

    func firstChangedLine(in lines: ClosedRange<Int>) -> Int? {
        guard let range = addedLines.first(where: { $0[0] <= lines.upperBound && $0[1] >= lines.lowerBound }) else {
            return nil
        }
        return max(range[0], lines.lowerBound)
    }
}

struct SwiftComment {
    let text: String
    let start: AbsolutePosition
    let length: SourceLength

    func isMechanical(in path: String) -> Bool {
        let body = text.dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("//"), body.hasPrefix("MARK:") { return true }
        if path.split(separator: "/").last == "Package.swift", text.hasPrefix("// swift-tools-version:") { return true }
        return ["SPDX-License-Identifier:", "SPDX-FileCopyrightText:", "Copyright "].contains { body.hasPrefix($0) }
    }
}

func comments(in tree: SourceFileSyntax) -> [SwiftComment] {
    var comments: [SwiftComment] = []
    for token in tree.tokens(viewMode: .sourceAccurate) {
        for (trivia, start) in [(token.leadingTrivia, token.position),
                                 (token.trailingTrivia, token.endPositionBeforeTrailingTrivia)] {
            var position = start
            for piece in trivia {
                defer { position += piece.sourceLength }
                switch piece {
                case .lineComment(let text), .blockComment(let text), .docLineComment(let text), .docBlockComment(let text):
                    comments.append(SwiftComment(text: text, start: position, length: piece.sourceLength))
                default:
                    break
                }
            }
        }
    }
    return comments
}

func addedComments(in tree: SourceFileSyntax, change: SwiftChange) -> [Int] {
    let locations = SourceLocationConverter(fileName: change.path, tree: tree)
    var remainingOldComments: [String: Int] = [:]
    var changed: [(comment: SwiftComment, line: Int)] = []
    for comment in comments(in: tree) where !comment.isMechanical(in: change.path) {
        let start = locations.location(for: comment.start).line
        let end = locations.location(for: comment.start + comment.length).line
        if let line = change.firstChangedLine(in: start...end) {
            changed.append((comment, line))
        } else {
            remainingOldComments[comment.text, default: 0] -= 1
        }
    }
    guard !changed.isEmpty else { return [] }
    for comment in comments(in: Parser.parse(source: change.previousSource)) {
        remainingOldComments[comment.text, default: 0] += 1
    }
    return changed.compactMap { comment, line in
        guard remainingOldComments[comment.text, default: 0] > 0 else { return line }
        remainingOldComments[comment.text, default: 0] -= 1
        return nil
    }
}

final class TimerLint: SyntaxVisitor {
    private let change: SwiftChange
    private let locations: SourceLocationConverter
    private(set) var lines: Set<Int> = []

    init(change: SwiftChange, tree: SourceFileSyntax) {
        self.change = change
        locations = SourceLocationConverter(fileName: change.path, tree: tree)
        super.init(viewMode: .sourceAccurate)
    }

    private func name(of expression: ExprSyntax) -> String? {
        if let generic = expression.as(GenericSpecializationExprSyntax.self) {
            return name(of: generic.expression)
        }
        if let call = expression.as(FunctionCallExprSyntax.self) {
            return name(of: call.calledExpression)
        }
        return expression.as(MemberAccessExprSyntax.self)?.declName.baseName.text
            ?? expression.as(DeclReferenceExprSyntax.self)?.baseName.text
    }

    private func isRawTimer(_ node: FunctionCallExprSyntax) -> Bool {
        let callee = node.calledExpression
        if let member = callee.as(MemberAccessExprSyntax.self) {
            let base = member.base.flatMap { name(of: $0) }
            switch member.declName.baseName.text {
            case "asyncAfter", "makeTimerSource":
                return true
            case "scheduledTimer", "publish", "TimerPublisher":
                return base == "Timer"
            case "sleep":
                return ["Task", "Thread", "ContinuousClock", "SuspendingClock", "Darwin"].contains { $0 == base }
            default:
                return false
            }
        }
        guard let name = name(of: callee) else { return false }
        if ["Timer", "CFRunLoopTimerCreate", "CFRunLoopTimerCreateWithHandler"].contains(name) { return true }
        return ["sleep", "usleep", "nanosleep"].contains(name) && node.arguments.first?.label == nil
    }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        guard isRawTimer(node) else { return .visitChildren }
        let callee = node.calledExpression
        let lastArgument = node.arguments.last(where: { !$0.expression.is(ClosureExprSyntax.self) })
        let start = locations.location(for: callee.positionAfterSkippingLeadingTrivia).line
        let end = locations.location(for: lastArgument?.endPositionBeforeTrailingTrivia ?? callee.endPositionBeforeTrailingTrivia).line
        if let line = change.firstChangedLine(in: start...end) { lines.insert(line) }
        return .visitChildren
    }
}

func isProductionSwift(_ path: String) -> Bool {
    let parts = path.split(separator: "/")
    guard let root = parts.first, parts.last != "Package.swift",
          !parts.contains(where: { $0.hasSuffix("Tests") }) else { return false }
    return root == "Packages" || root.hasPrefix("Ensemble")
}

let changes = try JSONDecoder().decode([SwiftChange].self, from: FileHandle.standardInput.readDataToEndOfFile())
var failed = false
for change in changes {
    let tree = Parser.parse(source: change.source)
    if isProductionSwift(change.path) {
        let timers = TimerLint(change: change, tree: tree)
        timers.walk(tree)
        for line in timers.lines.sorted() {
            print("\(change.path):\(line): warning: [prefer-event-driven-timing] Wait for the event or condition. Keep deliberate debounces, retries, timeouts, or periodic work in their owning policy.")
        }
    }
    for line in addedComments(in: tree, change: change) {
        print("\(change.path):\(line): error: [no-new-swift-comments] Remove the comment. Use names and types to make intent clear, or enforce the constraint in code, lint, or a behavioral test.")
        failed = true
    }
}
exit(failed ? 1 : 0)
