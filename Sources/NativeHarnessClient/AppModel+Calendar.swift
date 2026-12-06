import Foundation
import Observation

extension AppModel {
    func startCalendar(defaults: UserDefaults = .yardlet) {
        guard calendarPreferenceObserver == nil else { return }
        nonisolated(unsafe) let watched = defaults
        calendarPreferenceObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, CalendarPreference.isOn(in: watched) != self.calendar.isEnabled else { return }
                self.followCalendar(defaults: watched)
            }
        }
        followCalendar(defaults: defaults)
    }

    func followCalendar(defaults: UserDefaults = .yardlet) {
        let isOn = CalendarPreference.isOn(in: defaults)
        calendar.setEnabled(isOn)
        guard let connectorCenter else { return }
        let entries: [(CalendarAccount, any CalendarAccountTransport)]
        if calendarAccountWatch.isObserving {
            entries = connectorCenter.calendarAccounts()
        } else {
            calendarAccountWatch.isObserving = true
            nonisolated(unsafe) let defaults = defaults
            entries = withObservationTracking {
                _ = connectorCenter.cannotReadSavedSettings
                return connectorCenter.calendarAccounts()
            } onChange: { [weak self] in
                Task { @MainActor in
                    self?.calendarAccountWatch.isObserving = false
                    self?.followCalendar(defaults: defaults)
                }
            }
        }
        let ids = Set(entries.map { $0.0.id })
        let firstSnapshot = calendarAccountWatch.accountIDs == nil
        if firstSnapshot, entries.isEmpty, connectorCenter.cannotReadSavedSettings { return }
        if ids != calendarAccountWatch.accountIDs {
            let removed = (calendarAccountWatch.accountIDs ?? []).subtracting(ids)
            calendarAccountWatch.accountIDs = ids
            if !isOn {
                if firstSnapshot { calendar.setAccounts(entries) }
                for id in removed { calendar.forgetAccount(id) }
            }
        }
        guard isOn else { return }
        guard firstSnapshot || entries.map(\.0) != calendar.accounts else { return }
        calendar.setAccounts(entries)
    }
}
