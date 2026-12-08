import Foundation

struct HarnessSubtaskReference: Codable, Equatable, Hashable, Sendable {
    var taskID: String?
    var agentID: String?
    var toolUseID: String?
    var taskType: String?
    var ownedBySubagent: Bool?
    var parentTaskID: String?
    var model: String?

    var hasConversation: Bool { taskType == "local_agent" || agentID != nil }

    var isSubagentWork: Bool { ownedBySubagent == true || parentTaskID != nil }

    var json: JSONValue {
        var value: [String: JSONValue] = [:]
        if let taskID { value["taskID"] = .string(taskID) }
        if let agentID { value["agentID"] = .string(agentID) }
        if let toolUseID { value["toolUseID"] = .string(toolUseID) }
        if let taskType { value["taskType"] = .string(taskType) }
        if let ownedBySubagent { value["ownedBySubagent"] = .bool(ownedBySubagent) }
        if let parentTaskID { value["parentTaskID"] = .string(parentTaskID) }
        if let model { value["model"] = .string(model) }
        return .object(value)
    }

    init(taskID: String? = nil, agentID: String? = nil, toolUseID: String? = nil,
         taskType: String? = nil, ownedBySubagent: Bool? = nil, parentTaskID: String? = nil,
         model: String? = nil) {
        self.taskID = taskID
        self.agentID = agentID
        self.toolUseID = toolUseID
        self.taskType = taskType
        self.ownedBySubagent = ownedBySubagent
        self.parentTaskID = parentTaskID
        self.model = model
    }

    init?(json: JSONValue?) {
        guard let json, case .object = json else { return nil }
        self.init(taskID: json["taskID"]?.stringValue, agentID: json["agentID"]?.stringValue,
                  toolUseID: json["toolUseID"]?.stringValue, taskType: json["taskType"]?.stringValue,
                  ownedBySubagent: json["ownedBySubagent"]?.boolValue, parentTaskID: json["parentTaskID"]?.stringValue,
                  model: json["model"]?.stringValue)
        guard taskID != nil || agentID != nil || toolUseID != nil else { return nil }
    }
}

struct HarnessSubtaskTranscript: Sendable {
    let entries: [TranscriptEntry]
    let isTruncated: Bool
    var hasEarlierRecords = false
}

protocol HarnessSubtaskControlling: Actor {
    func stopSubtask(activityID: String, in session: HarnessSessionHandle) async throws
    func backgroundSubtask(activityID: String, in session: HarnessSessionHandle) async throws
}
