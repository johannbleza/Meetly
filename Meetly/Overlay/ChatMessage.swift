import Foundation

struct ChatImageAttachment: Equatable, Identifiable {
    let id: UUID
    let data: Data
    let mimeType: String

    init(id: UUID = UUID(), data: Data, mimeType: String = "image/jpeg") {
        self.id = id
        self.data = data
        self.mimeType = mimeType
    }
}

enum ChatMessageKind: Equatable {
    case transcript
    case userQuestion
    case assistantAnswer
}

enum ChatMessageSender: Equatable {
    case me
    case other
    case user
    case assistant

    var label: String {
        switch self {
        case .me: LiveSpeakerNames.shared.name(for: "me")
        case .other: LiveSpeakerNames.shared.name(for: "other")
        case .user: "You"
        case .assistant: "AI"
        }
    }
}

struct LiveCaption: Identifiable, Equatable {
    let speaker: ChatMessageSender
    var text: String

    var id: ChatMessageSender { speaker }
}

struct ChatMessage: Identifiable, Equatable {
    let id: UUID
    let kind: ChatMessageKind
    let sender: ChatMessageSender
    var text: String
    let timestamp: Date
    var isPartial: Bool
    var imageAttachments: [ChatImageAttachment]

    init(
        id: UUID = UUID(),
        kind: ChatMessageKind,
        sender: ChatMessageSender,
        text: String,
        timestamp: Date = .now,
        isPartial: Bool = false,
        imageAttachments: [ChatImageAttachment] = []
    ) {
        self.id = id
        self.kind = kind
        self.sender = sender
        self.text = text
        self.timestamp = timestamp
        self.isPartial = isPartial
        self.imageAttachments = imageAttachments
    }
}
