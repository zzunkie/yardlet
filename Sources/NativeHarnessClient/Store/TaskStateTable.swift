import Foundation
import Observation

@MainActor
final class TaskStateTable<Value> {
    @MainActor
    final class Cell: Observable {
        private let registrar = ObservationRegistrar()
        private var storage: Value?
        private(set) var isRead = false

        var value: Value? {
            get {
                isRead = true
                registrar.access(self, keyPath: \.value)
                return storage
            }
            set {
                isRead = false
                registrar.withMutation(of: self, keyPath: \.value) { storage = newValue }
            }
        }

        var unobservedValue: Value? { storage }
    }

    @MainActor
    private final class Membership: Observable {
        private let registrar = ObservationRegistrar()
        private var storage = 0

        var version: Int {
            get {
                registrar.access(self, keyPath: \.version)
                return storage
            }
            set {
                registrar.withMutation(of: self, keyPath: \.version) { storage = newValue }
            }
        }
    }

    private var cells: [UUID: Cell] = [:]
    private var presentIDs = Set<UUID>()
    private let membership = Membership()
    var didSet: ((UUID) -> Void)?
    var willRead: ((UUID) -> Void)?

    init(_ values: [UUID: Value] = [:]) {
        for (id, value) in values { self[id] = value }
    }

    subscript(id: UUID) -> Value? {
        get { cell(for: id).value }
        set {
            let cell = cell(for: id)
            cell.value = newValue
            if newValue == nil, !cell.isRead { cells[id] = nil }
            defer { didSet?(id) }
            let isPresent = newValue != nil
            guard isPresent != presentIDs.contains(id) else { return }
            if isPresent { presentIDs.insert(id) } else { presentIDs.remove(id) }
            membership.version &+= 1
        }
    }

    subscript(id: UUID, default standard: @autoclosure () -> Value) -> Value {
        get { self[id] ?? standard() }
        set { self[id] = newValue }
    }

    var cellCount: Int { cells.count }

    func unobservedValue(for id: UUID) -> Value? {
        cells[id]?.unobservedValue
    }

    var isEmpty: Bool {
        _ = membership.version
        return presentIDs.isEmpty
    }

    var dictionary: [UUID: Value] {
        _ = membership.version
        var values: [UUID: Value] = [:]
        values.reserveCapacity(presentIDs.count)
        for id in presentIDs {
            if let value = cells[id]?.value { values[id] = value }
        }
        return values
    }

    @discardableResult
    func removeValue(forKey id: UUID) -> Value? {
        guard presentIDs.contains(id) else { return nil }
        let previous = cells[id]?.value
        self[id] = nil
        return previous
    }

    func removeAll() {
        for id in presentIDs { self[id] = nil }
    }

    var reader: TaskStateReader<Value> { TaskStateReader(table: self) }

    private func cell(for id: UUID) -> Cell {
        if let cell = cells[id] { return cell }
        let cell = Cell()
        cells[id] = cell
        return cell
    }
}

@MainActor
struct TaskStateReader<Value> {
    fileprivate let table: TaskStateTable<Value>

    subscript(id: UUID) -> Value? {
        table.willRead?(id)
        return table[id]
    }
    var isEmpty: Bool { table.isEmpty }
    var dictionary: [UUID: Value] { table.dictionary }
}
