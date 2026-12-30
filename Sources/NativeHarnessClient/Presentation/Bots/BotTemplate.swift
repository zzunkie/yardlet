import Foundation

enum BotTemplate: String, CaseIterable, Equatable, Sendable {
    case watch, day, talk

    var title: String {
        switch self {
        case .watch: L10n.string("Watch")
        case .day: L10n.string("Daily check")
        case .talk: L10n.string("Ongoing advice")
        }
    }

    var detail: String {
        switch self {
        case .watch: L10n.string("Keeps an eye on postings or news and tells you only when there is something new")
        case .day: L10n.string("Finds mail you haven't answered and stalled work, and points out what to do today")
        case .talk: L10n.string("Remembers a conversation that runs for months, such as career or study")
        }
    }

    var look: BotCreatureLook {
        switch self {
        case .watch: BotCreatureLook(style: .clay, creature: .owl, tint: .sea)
        case .day: BotCreatureLook(style: .clay, creature: .hedgehog, tint: .ochre)
        case .talk: BotCreatureLook(style: .clay, creature: .frog, tint: .natural)
        }
    }

    func sketch(agent: String?, device: String, mailAccounts: [String]) -> BotSketch {
        switch self {
        case .watch:
            BotSketch(origin: .template(self), name: L10n.string("Watch bot name", fallback: "Watch"), look: look,
                      job: L10n.string("Check the pages and news I name, leave out what you showed me before, and pick what fits me."),
                      access: [BotAccessItem(kind: .web)],
                      schedule: BotSketchSchedule(name: L10n.string("Look around"), when: "daily 09:00",
                                                  task: L10n.string("Look for anything new worth showing me"), isOn: false),
                      example: L10n.string("A new posting matches what you were looking for. I put the link below."),
                      agent: agent, device: device)
        case .day:
            BotSketch(origin: .template(self), name: L10n.string("Daily bot name", fallback: "Day"), look: look,
                      job: L10n.string("On weekday mornings, look at my calendar and mail, and tell me only when there is something I must do myself."),
                      access: Set([BotAccessItem(kind: .calendar)] + (mailAccounts.first.map {
                          [BotAccessItem(kind: .mail, name: $0)] } ?? [BotAccessItem(kind: .mail)])),
                      schedule: BotSketchSchedule(name: L10n.string("Morning check"), when: "weekdays 11:00",
                                                  task: L10n.string("Look at today's calendar and mail I need to answer"),
                                                  isOn: false),
                      example: L10n.string("A customer asked by mail whether you can meet on Thursday. I drafted a reply."),
                      agent: agent, device: device)
        case .talk:
            BotSketch(origin: .template(self), name: L10n.string("Advice bot name", fallback: "Advice"), look: look,
                      job: L10n.string("Keep up a long conversation with me, remember what we decided, and pick it up where we left off."),
                      access: [], speaksFirst: .never,
                      example: L10n.string("Last month you said you would decide after the interview. How did it go?"),
                      agent: agent, device: device)
        }
    }
}
