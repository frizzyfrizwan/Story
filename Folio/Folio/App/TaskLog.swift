#if DEBUG
import Foundation

/// The steps of a task, for tests on made-up forms. It is compiled out of
/// release builds, holds no names, answers or file details, and stays in
/// memory unless Folio was started with `-task-log`.
@MainActor
enum TaskLog {
    enum Step: Equatable {
        case opened(practice: Bool)
        case blanksFound(Int)
        case answersAdded(Int)
        case copyMade
        case copySent
        case copyNotSent
        case askedForPro(String)
        case plansShown(Int)
        case purchase(String)
        case carriedOn
        case failed(Failure)
    }

    enum Failure: String { case noBlanks, unreadPages, export, prices }

    private(set) static var steps: [(step: Step, seconds: Double)] = []
    private static let start = Date()

    static func note(_ step: Step) {
        steps.append((step, Date().timeIntervalSince(start)))
        guard CommandLine.arguments.contains("-task-log") else { return }
        let lines = steps.map { String(format: "%7.1fs  %@", $0.seconds, "\($0.step)") }.joined(separator: "\n")
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        try? Data(lines.utf8).write(to: folder.appendingPathComponent("task-log-\(Int(start.timeIntervalSince1970)).txt"))
    }

    static func clear() { steps = [] }
}
#endif
