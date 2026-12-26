import Foundation

struct BrowserLoginImportRequest: Identifiable {
    enum Scope: Equatable {
        case task, newTasks, named(String), temporary

        var explanation: String {
            switch self {
            case .task:
                L10n.string("The sites you choose open signed in, in this task and in new tasks. Their cookies already in Yardlet are replaced.")
            case .newTasks:
                L10n.string("The sites you choose open signed in, in new tasks. Their cookies already in Yardlet are replaced.")
            case .named(let name):
                L10n.format("The sites you choose open signed in, in tasks that use the profile “%@”. Their cookies already in that profile are replaced.", name)
            case .temporary:
                L10n.string("The sites you choose open signed in, in this task until its tabs close.")
            }
        }
    }

    let id = UUID()
    var site: String?
    var scope: Scope = .task
}

extension BrowserHostClient {
    func loginImportRequest(forSession session: UUID, page address: String?, suffixes: PublicSuffixList) -> BrowserLoginImportRequest {
        let host = address.flatMap { URL(string: $0)?.host(percentEncoded: false) }
        let summary = profileSummary?(session)
        let scope: BrowserLoginImportRequest.Scope = switch summary?.kind {
        case .named: .named(summary?.name ?? "")
        case .ephemeral: .temporary
        default: .task
        }
        return BrowserLoginImportRequest(site: host.map { BrowserLoginImport.site(of: $0, suffixes: suffixes) }, scope: scope)
    }

    func loginImportProfiles(forSession session: UUID) -> [BrowserTabProfile?] {
        let current = profileForSession?(session)
        return current?.kind != nil ? [current] : [nil] + (current.map { [$0] } ?? [])
    }

    func importFromBrowser(_ profile: BrowserLoginImport.Profile, sites: [String], history: Bool, into profiles: [BrowserTabProfile?],
                           cookies readCookies: @escaping @Sendable () throws -> [BrowserImportedCookie]) async throws -> String {
        let addressHistory = history ? addressHistory : nil
        let readsHistory = addressHistory != nil
        let since = addressHistory?.importedUntil(profile.id)
        let read = try await Task.detached(priority: .userInitiated) {
            () throws -> (cookies: [BrowserImportedCookie], history: BrowserAddressHistory.Imported?) in
            let cookies = sites.isEmpty ? [] : try readCookies()
            return (cookies, readsHistory ? try BrowserLoginImport.history(in: profile, since: since) : nil)
        }.value
        var notice: [String] = []
        if !sites.isEmpty {
            let counts = try await importCookies(read.cookies, sites: sites, into: profiles)
            guard !counts.contains(-1) else { throw BrowserLoginImport.Failure.hostDidNotAnswer }
            notice.append(sites.count == 1
                          ? L10n.format("Imported the sign-in for %@ from %@.", sites[0], profile.browser.name)
                          : L10n.format("Imported sign-ins for %lld sites from %@.", Int64(sites.count), profile.browser.name))
        }
        if let addressHistory, let imported = read.history {
            addressHistory.merge(imported, from: profile.id)
            let pages = imported.pages.count + imported.searches.count
            notice.append(pages == 0 ? L10n.format("%@ had no new visit history.", profile.browser.name)
                          : pages == 1 ? L10n.format("Imported 1 page of visit history from %@.", profile.browser.name)
                          : L10n.format("Imported %lld pages of visit history from %@.", Int64(pages), profile.browser.name))
        }
        return notice.joined(separator: " ")
    }
}
