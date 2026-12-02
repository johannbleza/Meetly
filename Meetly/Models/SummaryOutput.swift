import Foundation

struct SummaryOutput: Codable {
    let title: String
    let summary: String
    let keyPoints: [String]
    let actionItems: [ActionItemOutput]
    var decisions: [String]? = nil
    var openQuestions: [String]? = nil
}
