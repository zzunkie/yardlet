import Foundation
import Observation
import YardletRemote

struct MailCalendarSignature: Equatable {
    var calendar: Bool
    var calendarAccounts: [CalendarAccount]
    var mailbox: Bool
    var mailAccounts: [MailAccount]
    var mailFavorites: [MailFavorite] = []
}

extension AppModelRemoteBridge {
    func mailCalendarState() -> RemoteMailCalendarState {
        guard let model else { return RemoteMailCalendarState() }
        let signature = observeMailCalendarIfNeeded(in: model)
        answeredMailCalendar = signature
        return RemoteMailCalendarState(calendar: signature.calendar, mailbox: signature.mailbox)
    }

    func setWatchingMailCalendar(_ watching: Bool) {
        watchesMailCalendar = watching
        if watching, let model { answeredMailCalendar = observeMailCalendarIfNeeded(in: model) }
    }

    private func observeMailCalendarIfNeeded(in model: AppModel) -> MailCalendarSignature {
        guard watchesMailCalendar, !isObservingMailCalendar else { return Self.mailCalendarSignature(of: model) }
        isObservingMailCalendar = true
        return withObservationTracking {
            Self.mailCalendarSignature(of: model)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isObservingMailCalendar = false
                self.mailCalendarMayHaveChanged()
            }
        }
    }

    private func mailCalendarMayHaveChanged() {
        guard watchesMailCalendar, let model else { return }
        let next = observeMailCalendarIfNeeded(in: model)
        guard next != answeredMailCalendar else { return }
        answeredMailCalendar = next
        changeHandler?(.mailCalendar)
    }

    private static func mailCalendarSignature(of model: AppModel) -> MailCalendarSignature {
        MailCalendarSignature(calendar: model.calendar.isEnabled, calendarAccounts: model.calendar.accounts,
                              mailbox: model.mailbox.isEnabled, mailAccounts: model.mailbox.accounts,
                              mailFavorites: model.mailbox.favorites)
    }

    func calendar(action: String, data: Data?) async -> Result<Data, RemoteError> {
        guard let center = model?.calendar, center.isEnabled else {
            return .failure(RemoteError(.unavailable, "The calendar is off on this \(HostWords.kind)"))
        }
        do {
            if action == "accounts" {
                return .success(RemoteCalendarWire.encode(RemoteCalendarWire.Accounts(
                    accounts: center.accounts, choices: center.choices, showsSchedules: center.showsSchedules,
                    timeZone: TimeZone.current.identifier)))
            }
            let call = try RemoteCalendarWire.decode(RemoteCalendarWire.Call.self, data)
            guard let account = center.account(call.accountID), let transport = center.transport(for: account.id) else {
                return .failure(RemoteError(.notFound, "No such calendar account"))
            }
            switch action {
            case "calendars":
                return .success(RemoteCalendarWire.encode(try await transport.calendars()))
            case "events":
                guard let calendar = call.calendar, calendar.id.accountID == account.id, let from = call.from, let to = call.to,
                      from < to, to.timeIntervalSince(from) <= RemoteCalendarWire.maxRange else {
                    return .failure(RemoteError(.badRequest, "events takes one of the account's calendars and a range"))
                }
                return .success(RemoteCalendarWire.encode(try await transport.events(in: calendar, from: from, to: to)))
            case "respond":
                guard let event = call.event, event.id.calendar.accountID == account.id, let response = call.response,
                      response != .needsAction, account.provider.answersInvitations else {
                    return .failure(RemoteError(.badRequest, "respond takes an invitation of the account and an answer"))
                }
                try await center.respond(to: event, response)
                return .success(Data("{}".utf8))
            default:
                return .failure(RemoteError(.unknownType, "Unknown calendar action"))
            }
        } catch let error as RemoteError {
            return .failure(error)
        } catch {
            let failure = CalendarCenter.failure(error)
            return .failure(RemoteError(.unavailable, failure.message, reason: failure.kind == .signInRequired ? .signIn : .failed))
        }
    }
}

extension AppModelRemoteBridge {
    func mail(action: String, data: Data?, files: [RemoteFile]) async -> Result<Data, RemoteError> {
        guard let center = model?.mailbox, center.isEnabled else {
            return .failure(RemoteError(.unavailable, "The mailbox is off on this computer"))
        }
        do {
            if action == "accounts" { return .success(RemoteMailWire.encode(Self.mailAccounts(of: center))) }
            if action == "setFavorites" { return .success(try await Self.setMailFavorites(data, in: center)) }
            let call = try RemoteMailWire.decode(RemoteMailWire.Call.self, data)
            guard let transport = center.account(call.accountID).flatMap({ center.transport(for: $0.id) }) else {
                return .failure(RemoteError(.notFound, "No such mail account"))
            }
            func value(_ text: String) -> Data { RemoteMailWire.encode(RemoteMailWire.Value(value: text)) }
            func required(_ value: String?) throws -> String {
                guard let value, !value.isEmpty else { throw RemoteError(.badRequest, "Missing argument") }
                return value
            }
            switch action {
            case "folders":
                return .success(RemoteMailWire.encode(try await transport.folders()))
            case "inbox":
                let part = call.part ?? .all
                guard part == .all || transport.abilities.supportsPromotionsSplit else {
                    throw RemoteError(.badRequest, "This account doesn't keep promotions apart")
                }
                return .success(RemoteMailWire.encode(try await transport.inbox(part, pageToken: call.pageToken)))
            case "list":
                guard let folder = call.folder else { throw RemoteError(.badRequest, "Missing folder") }
                return .success(RemoteMailWire.encode(try await transport.list(folder, pageToken: call.pageToken)))
            case "search":
                return .success(RemoteMailWire.encode(try await transport.search(try required(call.query), pageToken: call.pageToken)))
            case "thread":
                let thread = try await transport.thread(try required(call.threadID))
                return .success(RemoteMailWire.encode(MailPictures.fitting(thread, bytes: RemoteProtocol.maxServerMessageBytes / 2)))
            case "change":
                guard let change = call.change else { throw RemoteError(.badRequest, "Missing change") }
                try await Self.check(change, through: transport)
                try await transport.change(try required(call.threadID), change)
                return .success(Data("{}".utf8))
            case "saveDraft":
                guard let composition = call.composition else { throw RemoteError(.badRequest, "Missing composition") }
                let draft = composition.composition(accountID: call.accountID, files: files.map(\.url))
                return .success(value(try await transport.saveDraft(draft)))
            case "sendDraft":
                _ = try await transport.sendDraft(try required(call.draftID))
                return .success(Data("{}".utf8))
            case "discardDraft":
                try await transport.discardDraft(try required(call.draftID))
                return .success(Data("{}".utf8))
            case "draftID":
                return .success(value(try await transport.draftID(forMessage: try required(call.messageID))))
            case "changeCursor":
                return .success(value(try await transport.changeCursor()))
            case "changes":
                return .success(RemoteMailWire.encode(try await transport.changes(since: try required(call.cursor))))
            default:
                guard let answer = try await Self.mail(action, call, through: transport) else {
                    return .failure(RemoteError(.unknownType, "Unknown mail action"))
                }
                return .success(answer)
            }
        } catch let error as RemoteError {
            return .failure(error)
        } catch {
            if MailboxCenter.isSignInRefusal(error) { return .failure(RemoteError(.unavailable, "Sign in again", reason: .signIn)) }
            let failure = MailboxCenter.failure(error)
            return .failure(RemoteError(failure.kind == .gone ? .notFound : .unavailable, failure.message, reason: .failed))
        }
    }
}
