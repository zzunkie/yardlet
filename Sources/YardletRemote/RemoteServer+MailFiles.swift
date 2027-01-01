import Foundation

struct HeldMailFile {
    let id = UUID()
    var key: String
    var generation: Int
    var file: RemoteMailFile
    var usedAt: Date
}

extension RemoteServer {
    func readMailFile(_ requestID: String, _ data: Data?, request: RemoteRequest, on id: UUID) async {
        guard let data, let call = try? JSONDecoder().decode(RemoteMailFileCall.self, from: data),
              (1...RemoteProtocol.maxMailFileBytes).contains(call.limit), (0...call.limit).contains(call.offset) else {
            respond(.failure(requestID, RemoteError(.badRequest, "attachment takes a message's file, a limit and an offset")), to: id)
            return
        }
        let budgetKey = connections[id]?.deviceID ?? id.uuidString
        var budget = readBudgets[budgetKey] ?? RemoteRateBucket(
            capacity: Double(RemoteProtocol.readFileBudgetBytes),
            perSecond: Double(RemoteProtocol.readFileBudgetBytes) / RemoteProtocol.readFileBudgetWindow, now: now())
        let hasRoom = budget.hasTokens(now: now())
        readBudgets[budgetKey] = budget
        guard hasRoom else {
            respond(.failure(requestID, RemoteError(.rateLimited, "Files: at most 32 MiB per 10 s")), to: id)
            return
        }
        let file: RemoteMailFile
        if let held = connections[id]?.mailFile, held.key == call.key {
            let generation = await bridge.mailFileGeneration(data: data)
            guard mayStillReadMailCalendar(requestID, request: request, on: id) else { return }
            guard generation == held.generation, connections[id]?.mailFile?.id == held.id else {
                connections[id]?.mailFile = nil
                respond(.failure(requestID, RemoteError(.notFound, "The file's account is no longer read here")), to: id)
                return
            }
            file = held.file
        } else {
            connections[id]?.mailFile = nil
            guard mailFileReads.count < RemoteProtocol.maxMailFileReads else {
                respond(.failure(requestID, RemoteError(.rateLimited, "Other files are being read")), to: id)
                return
            }
            let bridge = bridge
            let reading = Task {
                let started = await bridge.mailFileGeneration(data: data)
                return (started, await bridge.mailAttachment(data: data))
            }
            mailFileReads[id] = reading
            let (started, result) = await reading.value
            let stopped = mailFileReads[id] != reading || reading.isCancelled
            if mailFileReads[id] == reading { mailFileReads[id] = nil }
            guard connections[id] != nil else { return }
            let generation = stopped ? nil : await bridge.mailFileGeneration(data: data)
            guard mayStillReadMailCalendar(requestID, request: request, on: id) else { return }
            guard !stopped, !result.isSuccess || (started != nil && generation == started) else {
                respond(.failure(requestID, RemoteError(.notFound, "The file's account is no longer read here")), to: id)
                return
            }
            switch result {
            case let .success(found) where found.data.count > call.limit:
                respond(.failure(requestID, RemoteError(.tooLarge, "The file is larger than the limit asked for")), to: id)
                return
            case let .success(found):
                file = found
                hold(HeldMailFile(key: call.key, generation: generation ?? 0, file: found, usedAt: now()), on: id)
            case let .failure(error):
                respond(.failure(requestID, error), to: id)
                return
            }
        }
        let size = file.data.count
        guard call.offset <= size else {
            respond(.failure(requestID, RemoteError(.badRequest, "The offset is past the file's end")), to: id)
            return
        }
        let end = min(size, call.offset + RemoteProtocol.maxReadPartBytes)
        let part = file.data.subdata(in: call.offset..<end)
        readBudgets[budgetKey]?.spend(Double(part.count), now: now())
        var response = RemoteResponse(re: requestID)
        response.name = file.name
        response.mediaType = file.mediaType
        response.size = size
        response.offset = call.offset
        response.data = part
        respond(response, to: id)
        if end >= size {
            connections[id]?.mailFile = nil
        } else {
            connections[id]?.mailFile?.usedAt = now()
        }
    }

    private func hold(_ held: HeldMailFile, on id: UUID) {
        connections[id]?.mailFile = held
        let heldID = held.id
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: RemoteProtocol.mailFileHeldFor)
                guard let self, await self.letsGoIdleMailFile(heldID, on: id) else { return }
            }
        }
    }

    private func letsGoIdleMailFile(_ heldID: UUID, on id: UUID) -> Bool {
        guard let held = connections[id]?.mailFile, held.id == heldID else { return false }
        let window = Double(RemoteProtocol.mailFileHeldFor.components.seconds)
        guard now().timeIntervalSince(held.usedAt) >= window else { return true }
        connections[id]?.mailFile = nil
        return false
    }
}

private extension Result {
    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}
