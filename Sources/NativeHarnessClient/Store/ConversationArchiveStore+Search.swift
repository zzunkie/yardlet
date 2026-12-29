import CSQLite
import Foundation

extension SQLiteConversationArchiveStore {
    private struct TermStats {
        let index: Int
        let spec: ConversationArchiveSearchTerm
        let orderedGrams: [(gram: String, count: Int)]
        let documentFrequency: Int
    }

    private struct RawSearchRow {
        let seq: Int64
        let taskID: UUID
        let itemKey: String
        let version: Int
        let orderKey: Double
        let kind: ConversationArchiveItemKind
        let timestamp: Date
        let payloadJSON: String
        let searchableText: String?
        let searchableNorm: String
    }

    func searchLocked(_ query: ConversationArchiveSearchQuery) throws -> [ConversationArchiveSearchHit] {
        let normalizedQuery = ConversationArchiveSearchTokenizer.normalize(query.query)
        let terms = ConversationArchiveSearch.termSpecs(from: normalizedQuery)
        let allowedIDs = query.scope.taskIDs
        guard !terms.isEmpty, !allowedIDs.isEmpty else { return [] }
        if let kinds = query.kinds, kinds.isEmpty { return [] }

        try ensureOpenLocked()
        let allowedStrings = allowedIDs.map(\.uuidString)
        let totalItems = try countScopedItemsLocked(taskIDs: allowedStrings)
        guard totalItems > 0 else { return [] }

        let taskRefs = try taskRefsLocked(taskIDs: allowedStrings)
        let stats = try collectTermStatsLocked(terms: terms, taskIDs: allowedStrings, taskRefs: taskRefs, kinds: query.kinds)
        let activeStats = stats.filter { $0.documentFrequency > 0 }
        guard !activeStats.isEmpty else { return [] }

        let idfByTerm = stats.map {
            ConversationArchiveSearch.idf(documentFrequency: $0.documentFrequency, totalDocuments: totalItems)
        }
        let rowsBySeq = try collectCandidateRowsLocked(
            activeStats: activeStats,
            taskIDs: allowedStrings,
            taskRefs: taskRefs,
            kinds: query.kinds,
            limit: query.limit
        )
        return try scoreAndBuildHitsLocked(
            rowsBySeq: rowsBySeq,
            normalizedQuery: normalizedQuery,
            terms: terms,
            idfByTerm: idfByTerm,
            limit: query.limit
        )
    }

    private func collectTermStatsLocked(
        terms: [ConversationArchiveSearchTerm],
        taskIDs: [String],
        taskRefs: [Int64],
        kinds: Set<ConversationArchiveItemKind>?
    ) throws -> [TermStats] {
        var stats: [TermStats] = []
        stats.reserveCapacity(terms.count)
        for (index, spec) in terms.enumerated() {
            if spec.isSingleCharacter {
                let df = try countSingleCharLocked(term: spec.lookupToken, taskIDs: taskIDs, kinds: kinds)
                stats.append(TermStats(index: index, spec: spec, orderedGrams: [], documentFrequency: df))
            } else {
                var counted: [(gram: String, count: Int)] = []
                counted.reserveCapacity(spec.lookupBigrams.count)
                var minCount = Int.max
                for gram in spec.lookupBigrams {
                    let count = try countGramLocked(gram: gram, taskRefs: taskRefs, kinds: kinds)
                    counted.append((gram, count))
                    minCount = min(minCount, count)
                    if count == 0 { break }
                }
                counted.sort { $0.count < $1.count }
                stats.append(TermStats(
                    index: index,
                    spec: spec,
                    orderedGrams: counted,
                    documentFrequency: minCount == Int.max ? 0 : minCount
                ))
            }
        }
        return stats
    }

    private func collectCandidateRowsLocked(
        activeStats: [TermStats],
        taskIDs: [String],
        taskRefs: [Int64],
        kinds: Set<ConversationArchiveItemKind>?,
        limit: Int
    ) throws -> [Int64: RawSearchRow] {
        let perTermCap = max(limit * 8, 300)
        let personBoostCap = max(limit * 4, 100)
        let allowsUserMessages = kinds?.contains(.userMessage) ?? true

        var candidateSeqs: [Int64] = []
        var seenSeqs: Set<Int64> = []
        func appendSeqs(_ seqs: [Int64]) {
            for seq in seqs where seenSeqs.insert(seq).inserted {
                candidateSeqs.append(seq)
            }
        }

        let activeBigramStats = activeStats
            .filter { !$0.spec.isSingleCharacter }
            .sorted { $0.documentFrequency < $1.documentFrequency }

        var rarestPerTerm: [String] = []
        var seenRarest: Set<String> = []
        for stat in activeBigramStats {
            if let gram = stat.orderedGrams.first?.gram, seenRarest.insert(gram).inserted {
                rarestPerTerm.append(gram)
            }
        }
        if rarestPerTerm.count >= 2 {
            appendSeqs(try queryMultiTermOverlapLocked(
                grams: rarestPerTerm,
                taskRefs: taskRefs,
                kinds: kinds,
                limit: max(limit * 8, 400)
            ))
        }

        for stat in activeBigramStats {
            let termGrams = Array(stat.orderedGrams.prefix(4).map(\.gram))
            appendSeqs(try queryTermSequencesLocked(
                grams: termGrams,
                taskRefs: taskRefs,
                kinds: kinds,
                limit: perTermCap
            ))
            if allowsUserMessages, kinds != [.userMessage], stat.documentFrequency > perTermCap {
                appendSeqs(try queryTermSequencesLocked(
                    grams: termGrams,
                    taskRefs: taskRefs,
                    kinds: [.userMessage],
                    limit: personBoostCap
                ))
            }
        }

        let activeSingleCharStats = activeStats
            .filter { $0.spec.isSingleCharacter }
            .sorted { $0.documentFrequency < $1.documentFrequency }

        var rowsBySeq: [Int64: RawSearchRow] = [:]
        if activeSingleCharStats.count >= 2 {
            for row in try scanSingleCharacterCandidatesLocked(
                taskIDs: taskIDs,
                terms: activeSingleCharStats.map(\.spec.lookupToken),
                kinds: kinds,
                perChunkLimit: max(limit * 4, 200)
            ) {
                rowsBySeq[row.seq] = row
            }
        }
        for stat in activeSingleCharStats {
            for row in try scanSingleCharacterCandidatesLocked(
                taskIDs: taskIDs,
                terms: [stat.spec.lookupToken],
                kinds: kinds,
                perChunkLimit: perTermCap
            ) {
                rowsBySeq[row.seq] = row
            }
            if allowsUserMessages, stat.documentFrequency > perTermCap {
                for row in try scanSingleCharacterCandidatesLocked(
                    taskIDs: taskIDs,
                    terms: [stat.spec.lookupToken],
                    kinds: [.userMessage],
                    perChunkLimit: personBoostCap
                ) {
                    rowsBySeq[row.seq] = row
                }
            }
        }

        let missingSeqs = candidateSeqs.filter { rowsBySeq[$0] == nil }
        if !missingSeqs.isEmpty {
            for row in try fetchSearchRowsLocked(sequences: missingSeqs, kinds: kinds) {
                rowsBySeq[row.seq] = row
            }
        }
        return rowsBySeq
    }

    private func scoreAndBuildHitsLocked(
        rowsBySeq: [Int64: RawSearchRow],
        normalizedQuery: String,
        terms: [ConversationArchiveSearchTerm],
        idfByTerm: [Double],
        limit: Int
    ) throws -> [ConversationArchiveSearchHit] {
        struct ScoredCandidate {
            let row: RawSearchRow
            let speaker: ConversationArchiveSpeaker
            let eval: ConversationArchiveSearch.MatchEvaluation
            let rank: ConversationArchiveSearch.RankKey
        }

        let decoder = JSONDecoder()
        var scored: [ScoredCandidate] = []
        scored.reserveCapacity(rowsBySeq.count)
        for row in rowsBySeq.values {
            let eval = ConversationArchiveSearch.evaluate(
                normalizedText: row.searchableNorm,
                normalizedQuery: normalizedQuery,
                terms: terms,
                idfByTerm: idfByTerm
            )
            guard eval.matched else { continue }
            let speaker: ConversationArchiveSpeaker
            if row.kind == .userMessage {
                let payload = (try? decoder.decode(ConversationArchivePayload.self, from: Data(row.payloadJSON.utf8)))
                    ?? ConversationArchivePayload()
                speaker = ConversationArchiveSpeaker.classify(kind: .userMessage, payload: payload)
            } else {
                speaker = ConversationArchiveSpeaker.classify(kind: row.kind, payload: ConversationArchivePayload())
            }
            scored.append(ScoredCandidate(
                row: row,
                speaker: speaker,
                eval: eval,
                rank: ConversationArchiveSearch.RankKey(
                    exactPhrase: eval.exactPhrase,
                    score: eval.score,
                    isDirectPerson: speaker.isDirectPersonMessage,
                    timestamp: row.timestamp,
                    sequence: row.seq
                )
            ))
        }

        scored.sort { ConversationArchiveSearch.ranksBefore($0.rank, $1.rank) }
        let top = Array(scored.prefix(limit))
        let positionStmt = try prepareLocked("""
            SELECT COUNT(*) FROM archive_items
            WHERE task_id = ? AND (order_key < ? OR (order_key = ? AND seq < ?));
            """)
        defer { sqlite3_finalize(positionStmt) }

        let payloadStmt = try prepareLocked("SELECT payload_json FROM archive_items WHERE seq = ?;")
        defer { sqlite3_finalize(payloadStmt) }

        var hits: [ConversationArchiveSearchHit] = []
        hits.reserveCapacity(top.count)
        for candidate in top {
            let row = candidate.row
            var text = row.searchableText ?? ""
            if row.searchableText == nil {
                var payloadJSON = row.payloadJSON
                if payloadJSON.isEmpty {
                    sqlite3_reset(payloadStmt)
                    sqlite3_bind_int64(payloadStmt, 1, row.seq)
                    if try stepRowLocked(payloadStmt) { payloadJSON = columnText(payloadStmt, 0) }
                }
                let payload = (try? decoder.decode(ConversationArchivePayload.self, from: Data(payloadJSON.utf8)))
                    ?? ConversationArchivePayload()
                text = ConversationArchiveIndexing.derivedText(kind: row.kind, payload: payload)
            }
            sqlite3_reset(positionStmt)
            sqlite3_clear_bindings(positionStmt)
            bindText(row.taskID.uuidString, to: 1, in: positionStmt)
            sqlite3_bind_double(positionStmt, 2, row.orderKey)
            sqlite3_bind_double(positionStmt, 3, row.orderKey)
            sqlite3_bind_int64(positionStmt, 4, row.seq)
            let position = (try stepRowLocked(positionStmt)) ? Int(sqlite3_column_int64(positionStmt, 0)) : 0
            let snippetResult = ConversationArchiveSearch.snippet(
                from: text,
                normalizedQuery: normalizedQuery,
                preferredAnchor: candidate.eval.bestAnchorToken,
                terms: terms
            )
            hits.append(ConversationArchiveSearchHit(
                taskID: row.taskID,
                sequence: row.seq,
                itemKey: row.itemKey,
                version: row.version,
                position: position,
                kind: row.kind,
                speaker: candidate.speaker,
                timestamp: row.timestamp,
                snippet: snippetResult.snippet,
                matchRangeInSnippet: snippetResult.matchRange
            ))
        }
        return hits
    }

    private func forEachChunk<Element>(of values: [Element], _ body: (ArraySlice<Element>) throws -> Void) throws {
        var offset = 0
        while offset < values.count {
            let end = min(offset + Self.taskIDChunkSize, values.count)
            try body(values[offset..<end])
            offset = end
        }
    }

    private func taskRefsLocked(taskIDs: [String]) throws -> [Int64] {
        var refs: [Int64] = []
        try forEachChunk(of: taskIDs) { chunk in
            let statement = try prepareLocked(
                "SELECT id FROM archive_tasks WHERE task_id IN (\(Self.placeholders(chunk.count))) ORDER BY id;"
            )
            defer { sqlite3_finalize(statement) }
            for (index, id) in chunk.enumerated() { bindText(id, to: Int32(index + 1), in: statement) }
            while try stepRowLocked(statement) { refs.append(sqlite3_column_int64(statement, 0)) }
        }
        return refs
    }

    private func countScopedItemsLocked(taskIDs: [String]) throws -> Int {
        var total = 0
        try forEachChunk(of: taskIDs) { chunk in
            let placeholders = Self.placeholders(chunk.count)
            let statement = try prepareLocked(
                "SELECT COALESCE(SUM(item_count), 0) FROM archive_tasks WHERE task_id IN (\(placeholders));"
            )
            defer { sqlite3_finalize(statement) }
            for (index, id) in chunk.enumerated() { bindText(id, to: Int32(index + 1), in: statement) }
            if try stepRowLocked(statement) { total += Int(sqlite3_column_int64(statement, 0)) }
        }
        return total
    }

    private func countGramLocked(
        gram: String,
        taskRefs: [Int64],
        kinds: Set<ConversationArchiveItemKind>?
    ) throws -> Int {
        let sortedKinds = kinds.map { $0.map(\.rawValue).sorted() }
        let joinClause = sortedKinds?.isEmpty == false ? " JOIN archive_items i ON i.seq = g.item_seq" : ""
        let kindClause = Self.kindClause(for: sortedKinds, column: "i.kind")
        var total = 0
        try forEachChunk(of: taskRefs) { chunk in
            let placeholders = Self.placeholders(chunk.count)
            let statement = try prepareLocked("""
                SELECT COUNT(*) FROM archive_ngrams g\(joinClause)
                WHERE g.gram = ? AND g.task_ref IN (\(placeholders))\(kindClause);
                """)
            defer { sqlite3_finalize(statement) }
            var bindIndex: Int32 = 1
            bindText(gram, to: bindIndex, in: statement)
            bindIndex += 1
            for ref in chunk { sqlite3_bind_int64(statement, bindIndex, ref); bindIndex += 1 }
            if let sortedKinds {
                for kindRaw in sortedKinds { bindText(kindRaw, to: bindIndex, in: statement); bindIndex += 1 }
            }
            if try stepRowLocked(statement) { total += Int(sqlite3_column_int64(statement, 0)) }
        }
        return total
    }

    private func countSingleCharLocked(
        term: String,
        taskIDs: [String],
        kinds: Set<ConversationArchiveItemKind>?
    ) throws -> Int {
        let pattern = Self.likePattern(for: term)
        let sortedKinds = kinds.map { $0.map(\.rawValue).sorted() }
        let kindClause = Self.kindClause(for: sortedKinds)
        var total = 0
        try forEachChunk(of: taskIDs) { chunk in
            let statement = try prepareLocked("""
                SELECT COUNT(*) FROM archive_items
                WHERE task_id IN (\(Self.placeholders(chunk.count)))\(kindClause) AND searchable_norm LIKE ? ESCAPE '\\';
                """)
            defer { sqlite3_finalize(statement) }
            var bindIndex: Int32 = 1
            for id in chunk { bindText(id, to: bindIndex, in: statement); bindIndex += 1 }
            if let sortedKinds {
                for kindRaw in sortedKinds { bindText(kindRaw, to: bindIndex, in: statement); bindIndex += 1 }
            }
            bindText(pattern, to: bindIndex, in: statement)
            if try stepRowLocked(statement) { total += Int(sqlite3_column_int64(statement, 0)) }
        }
        return total
    }

    private func queryMultiTermOverlapLocked(
        grams: [String],
        taskRefs: [Int64],
        kinds: Set<ConversationArchiveItemKind>?,
        limit: Int
    ) throws -> [Int64] {
        var bestBySeq: [Int64: Int] = [:]
        let gramPlaceholders = Self.placeholders(grams.count)
        let sortedKinds = kinds.map { $0.map(\.rawValue).sorted() }
        let joinClause = sortedKinds?.isEmpty == false ? " JOIN archive_items i ON i.seq = g.item_seq" : ""
        let kindClause = Self.kindClause(for: sortedKinds, column: "i.kind")
        try forEachChunk(of: taskRefs) { chunk in
            let statement = try prepareLocked("""
                SELECT g.item_seq, COUNT(*) AS overlap
                FROM archive_ngrams g\(joinClause)
                WHERE g.gram IN (\(gramPlaceholders)) AND g.task_ref IN (\(Self.placeholders(chunk.count)))\(kindClause)
                GROUP BY g.item_seq
                HAVING overlap >= 2
                ORDER BY overlap DESC, g.item_seq DESC
                LIMIT ?;
                """)
            defer { sqlite3_finalize(statement) }
            var bindIndex: Int32 = 1
            for gram in grams { bindText(gram, to: bindIndex, in: statement); bindIndex += 1 }
            for ref in chunk { sqlite3_bind_int64(statement, bindIndex, ref); bindIndex += 1 }
            if let sortedKinds {
                for kindRaw in sortedKinds { bindText(kindRaw, to: bindIndex, in: statement); bindIndex += 1 }
            }
            sqlite3_bind_int64(statement, bindIndex, Int64(limit))
            while try stepRowLocked(statement) {
                let seq = sqlite3_column_int64(statement, 0)
                let overlap = Int(sqlite3_column_int64(statement, 1))
                bestBySeq[seq] = max(bestBySeq[seq] ?? 0, overlap)
            }
        }
        return bestBySeq
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key > $1.key }
            .prefix(limit)
            .map(\.key)
    }

    private func queryTermSequencesLocked(
        grams: [String],
        taskRefs: [Int64],
        kinds: Set<ConversationArchiveItemKind>?,
        limit: Int
    ) throws -> [Int64] {
        var collected: [Int64] = []
        var seen: Set<Int64> = []
        let gramPlaceholders = Self.placeholders(grams.count)
        let gramPredicate = grams.count == 1 ? "g.gram = ?" : "g.gram IN (\(gramPlaceholders))"
        let sortedKinds = kinds.map { $0.map(\.rawValue).sorted() }
        let joinClause = sortedKinds?.isEmpty == false ? " JOIN archive_items i ON i.seq = g.item_seq" : ""
        let kindPredicate = Self.kindClause(for: sortedKinds, column: "i.kind")
        let groupClause = grams.count > 1 ? " GROUP BY g.item_seq HAVING COUNT(*) = ?" : ""

        try forEachChunk(of: taskRefs) { chunk in
            let sql = """
                SELECT g.item_seq
                FROM archive_ngrams g\(joinClause)
                WHERE \(gramPredicate) AND g.task_ref IN (\(Self.placeholders(chunk.count)))\(kindPredicate)\(groupClause)
                ORDER BY g.item_seq DESC
                LIMIT ?;
                """
            let statement = try prepareLocked(sql)
            defer { sqlite3_finalize(statement) }
            var bindIndex: Int32 = 1
            for gram in grams { bindText(gram, to: bindIndex, in: statement); bindIndex += 1 }
            for ref in chunk { sqlite3_bind_int64(statement, bindIndex, ref); bindIndex += 1 }
            if let sortedKinds {
                for kindRaw in sortedKinds { bindText(kindRaw, to: bindIndex, in: statement); bindIndex += 1 }
            }
            if grams.count > 1 { sqlite3_bind_int64(statement, bindIndex, Int64(grams.count)); bindIndex += 1 }
            sqlite3_bind_int64(statement, bindIndex, Int64(limit))
            while try stepRowLocked(statement) {
                let seq = sqlite3_column_int64(statement, 0)
                if seen.insert(seq).inserted { collected.append(seq) }
            }
        }
        collected.sort(by: >)
        return Array(collected.prefix(limit))
    }

    private func fetchSearchRowsLocked(
        sequences: [Int64],
        kinds: Set<ConversationArchiveItemKind>?
    ) throws -> [RawSearchRow] {
        var rows: [RawSearchRow] = []
        let sortedKinds = kinds.map { $0.map(\.rawValue).sorted() }
        let kindClause = Self.kindClause(for: sortedKinds)
        try forEachChunk(of: sequences) { chunk in
            let statement = try prepareLocked("""
                SELECT seq, task_id, item_key, version, order_key, kind, timestamp, payload_json, searchable_text, searchable_norm
                FROM archive_items
                WHERE seq IN (\(Self.placeholders(chunk.count)))\(kindClause);
                """)
            defer { sqlite3_finalize(statement) }
            var bindIndex: Int32 = 1
            for seq in chunk { sqlite3_bind_int64(statement, bindIndex, seq); bindIndex += 1 }
            if let sortedKinds {
                for kindRaw in sortedKinds { bindText(kindRaw, to: bindIndex, in: statement); bindIndex += 1 }
            }
            while try stepRowLocked(statement) {
                if let row = decodeRawSearchRow(statement, kinds: kinds) { rows.append(row) }
            }
        }
        return rows
    }

    private func scanSingleCharacterCandidatesLocked(
        taskIDs: [String],
        terms: [String],
        kinds: Set<ConversationArchiveItemKind>?,
        perChunkLimit: Int
    ) throws -> [RawSearchRow] {
        var rows: [RawSearchRow] = []
        let patterns = terms.map(Self.likePattern(for:))
        let likeClauses = Array(repeating: "searchable_norm LIKE ? ESCAPE '\\'", count: patterns.count)
            .joined(separator: " AND ")
        let sortedKinds = kinds.map { $0.map(\.rawValue).sorted() }
        let kindClause = Self.kindClause(for: sortedKinds)
        try forEachChunk(of: taskIDs) { chunk in
            let statement = try prepareLocked("""
                SELECT seq, task_id, item_key, version, order_key, kind, timestamp, payload_json, searchable_text, searchable_norm
                FROM archive_items
                WHERE task_id IN (\(Self.placeholders(chunk.count)))\(kindClause) AND \(likeClauses)
                ORDER BY timestamp DESC, seq DESC
                LIMIT ?;
                """)
            defer { sqlite3_finalize(statement) }
            var bindIndex: Int32 = 1
            for id in chunk { bindText(id, to: bindIndex, in: statement); bindIndex += 1 }
            if let sortedKinds {
                for kindRaw in sortedKinds { bindText(kindRaw, to: bindIndex, in: statement); bindIndex += 1 }
            }
            for pattern in patterns { bindText(pattern, to: bindIndex, in: statement); bindIndex += 1 }
            sqlite3_bind_int64(statement, bindIndex, Int64(perChunkLimit))
            while try stepRowLocked(statement) {
                if let row = decodeRawSearchRow(statement, kinds: kinds) { rows.append(row) }
            }
        }
        return rows
    }

    private func decodeRawSearchRow(
        _ statement: OpaquePointer,
        kinds: Set<ConversationArchiveItemKind>?
    ) -> RawSearchRow? {
        let seq = sqlite3_column_int64(statement, 0)
        guard let taskID = UUID(uuidString: columnText(statement, 1)) else { return nil }
        let itemKey = columnText(statement, 2)
        let version = Int(sqlite3_column_int64(statement, 3))
        let orderKey = sqlite3_column_double(statement, 4)
        let kind = ConversationArchiveItemKind(rawValue: columnText(statement, 5)) ?? .assistantMessage
        if let kinds, !kinds.contains(kind) { return nil }
        let timestamp = Date(timeIntervalSince1970: sqlite3_column_double(statement, 6))
        let payloadJSON = kind == .userMessage ? columnText(statement, 7) : ""
        let searchableText = optionalColumnText(statement, 8)
        let searchableNorm = columnText(statement, 9)
        return RawSearchRow(
            seq: seq,
            taskID: taskID,
            itemKey: itemKey,
            version: version,
            orderKey: orderKey,
            kind: kind,
            timestamp: timestamp,
            payloadJSON: payloadJSON,
            searchableText: searchableText,
            searchableNorm: searchableNorm
        )
    }

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ",")
    }

    private static func likePattern(for term: String) -> String {
        let escaped = term
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        return "%\(escaped)%"
    }

    private static func kindClause(for sortedKinds: [String]?, column: String = "kind") -> String {
        guard let sortedKinds, !sortedKinds.isEmpty else { return "" }
        return " AND \(column) IN (\(placeholders(sortedKinds.count)))"
    }
}
