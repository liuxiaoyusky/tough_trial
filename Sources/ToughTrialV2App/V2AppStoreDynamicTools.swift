import Foundation
import ToughTrialV2Core

extension V2AppStore {
    func assistantToolCatalog() -> V2ToolCatalog {
        let base = engine.registeredToolCatalog()
        let hostTools = V2AssistantContextTools.descriptors + V2TranscriptionAssistant.descriptors + V2AlarmTools.descriptors + [V2ClockAlarmTools.descriptor]
        return V2ToolCatalogBuilder.make(runtime: engine.moduleRuntime,
            additional: base.tools.filter { !Set(V2ToolCatalogBuilder.builtinTools.map(\.id)).contains($0.id) } + hostTools,
            registeredToolIDs: Set(base.tools.map(\.id)).union(hostTools.map(\.id)))
    }

    func bindDynamicTools(to dependencies: inout V2AssistantDependencies) {
        dependencies.toolExecutorForSnapshot = { [weak self] snapshot in
            guard let self else { return { _, _ in throw V2AssistantTurnError.toolUnavailable } }
            var pinned = self.makeBaseAssistantDependencies()
            pinned.modelSnapshot = { snapshot }
            self.bindDynamicTools(to: &pinned)
            return pinned.executeTool
        }
        let modelSnapshot = dependencies.modelSnapshot
        dependencies.toolCatalog = { [weak self] in
            guard let self else { throw V2AssistantTurnError.toolUnavailable }
            return self.assistantToolCatalog()
        }
        dependencies.contextMemories = { [weak self] reference, date in
            guard let self, self.engine.moduleRuntime.availability("core.notes").isActive else { return [] }
            return self.memoryEngine.activeRecords(taskID: reference?.id, contextID: reference?.contextID, at: date)
        }
        dependencies.allMemoryRecords = { [weak self] in
            guard let self, self.engine.moduleRuntime.availability("core.notes").isActive else { return [] }
            return self.memoryEngine.snapshot.records
        }
        dependencies.recoverToolOperations = { [weak self] requestID in
            (self?.engine.snapshot.toolOperations.filter { $0.result.assistantRequestID == requestID }.map(\.result) ?? [])
                + (self?.alarmService.recover(requestID: requestID) ?? [])
                + (self?.clockAlarmService.recover(requestID: requestID) ?? [])
        }
        dependencies.executeTool = { [weak self] call, context in
            guard let self else { throw V2AssistantTurnError.toolUnavailable }
            let catalog = self.assistantToolCatalog()
            let (descriptor, arguments) = try catalog.validate(call)
            let ticket = try self.engine.moduleRuntime.ticket(for: descriptor.requiredModules + ["core.assistant"])
            if V2TranscriptionAssistant.ids.contains(call.toolID) {
                return try self.readAssistantTranscription(call, arguments: arguments, context: context)
            }
            guard self.canWrite else { throw V2AssistantTurnError.persistenceUnavailable }
            if call.toolID == V2ClockAlarmTools.createID {
                return try await self.clockAlarmService.execute(call, context: context,
                    requiresConfirmation: V2ScheduleSettings.requiresConfirmation, timeZone: self.calendar.timeZone)
            }
            if call.toolID == V2AlarmTools.manageID || call.toolID == V2AlarmTools.listID {
                return try await self.alarmService.execute(call, context: context,
                    requiresConfirmation: V2ScheduleSettings.requiresConfirmation, timeZone: self.calendar.timeZone)
            }
            var proposal: V2ScheduleProposal?
            if call.toolID == "core.tasks.schedule",
               self.engine.snapshot.toolOperations.contains(where: { $0.id == context.operationID }) == false {
                guard context.intent == .explicitWrite else {
                    return .init(toolID: call.toolID, state: .blocked, operationID: context.operationID,
                        idempotencyKey: context.idempotencyKey, summary: "本轮没有明确的日程修改请求，未改动任务。").bound(to: call, context: context)
                }
                let baseline = self.engine.snapshot
                let model = try modelSnapshot()
                let outcome = try await model.generateSchedule(.init(userText: context.submittedText,
                    conversation: context.conversation, snapshot: baseline, referenceDate: Date(), timeZoneIdentifier: self.calendar.timeZone.identifier,
                    context: context.assistantContext ?? .init()))
                try self.engine.moduleRuntime.validate(ticket)
                guard baseline.tasks == self.engine.snapshot.tasks, baseline.planItems == self.engine.snapshot.planItems,
                      baseline.taskContexts == self.engine.snapshot.taskContexts,
                      baseline.executionSegments == self.engine.snapshot.executionSegments else { throw V2RegisteredToolError.conflict }
                switch outcome {
                case let .proposal(value): proposal = V2AssistantScheduleContext.preservingToday(value,
                    userText: context.submittedText, at: Date(), timeZoneIdentifier: self.calendar.timeZone.identifier)
                case let .clarification(question):
                    return .init(toolID: call.toolID, state: .needsInformation, operationID: context.operationID,
                        idempotencyKey: context.idempotencyKey, summary: question).bound(to: call, context: context)
                }
            }
            try self.engine.moduleRuntime.validate(ticket)
            let result: V2ToolExecutionResult
            do {
                result = try self.engine.executeRegisteredTool(call, context: context,
                    requiresConfirmation: V2ScheduleSettings.requiresConfirmation,
                    scheduleProposal: proposal, calendar: self.calendar)
            } catch {
                // Keep a retryable card; a committed receipt always wins after a
                // response/save interruption, so retry never repeats a write.
                if let saved = self.engine.snapshot.toolOperations.first(where: { $0.id == context.operationID }) {
                    return saved.result
                }
                let state: V2ToolExecutionState = error is V2RegisteredToolError ? .needsInformation : .failed
                let failed = V2ToolExecutionResult(toolID: call.toolID, state: state, operationID: context.operationID,
                    idempotencyKey: context.idempotencyKey, summary: (error as? LocalizedError)?.errorDescription ?? "操作尚未保存，请重试。")
                    .bound(to: call, context: context)
                self.didExecuteTool(failed)
                return failed
            }
            self.didExecuteTool(result)
            return await self.withReminderStatus(result)
        }
        dependencies.confirmTool = { [weak self] result in
            guard let self, self.canWrite else { throw V2AssistantTurnError.persistenceUnavailable }
            try self.engine.moduleRuntime.require(["core.assistant"])
            if result.toolID == V2ClockAlarmTools.createID { return try await self.clockAlarmService.confirm(result) }
            if result.toolID == V2AlarmTools.manageID { return try await self.alarmService.confirm(result) }
            let updated = try self.engine.confirmRegisteredTool(operationID: result.operationID, calendar: self.calendar)
            self.didExecuteTool(updated)
            return await self.withReminderStatus(updated)
        }
        dependencies.undoTool = { [weak self] result in
            guard let self, self.canWrite else { throw V2AssistantTurnError.persistenceUnavailable }
            try self.engine.moduleRuntime.require(["core.assistant"])
            if result.toolID == V2AlarmTools.manageID { return try await self.alarmService.undo(result) }
            let updated = try self.engine.undoRegisteredTool(operationID: result.operationID)
            self.didExecuteTool(updated)
            return updated
        }
    }

    private func readAssistantTranscription(_ call: V2AgentToolCall, arguments: V2ToolArguments,
                                           context: V2ToolExecutionContext) throws -> V2ToolExecutionResult {
        let records: [V2TranscriptionRecord]
        do { records = try V2TranscriptionStore.readRecords(directory: transcriptionDirectory) }
        catch {
            return .init(toolID: call.toolID, state: .failed, operationID: context.operationID,
                idempotencyKey: context.idempotencyKey,
                summary: "本机转录库读取失败，无法确认记录和进展；请到转录页检查。原文件未改动。")
                .bound(to: call, context: context)
        }
        let result = try call.toolID == "core.transcription.search"
            ? V2TranscriptionAssistant.search(records, query: arguments.string("query") ?? "")
            : V2TranscriptionAssistant.read(records, reference: arguments.string("recordReference") ?? "",
                offset: arguments.integer("offset") ?? 0)
        let summary: String
        if let record = result.records.first {
            summary = call.toolID == "core.transcription.search" ? "找到 \(result.totalMatches) 条本机转录记录。"
                : record.transcriptCharacters == 0 ? "《\(record.title)》尚无已保存文字。"
                : "已读取《\(record.title)》\(record.partial ? "的已保存部分文字" : "的转录文字")。"
        } else { summary = result.message }
        return .init(toolID: call.toolID, state: .applied, operationID: context.operationID,
            idempotencyKey: context.idempotencyKey, summary: summary,
            entityReferences: result.records.map(\.reference), observation: try result.json())
            .bound(to: call, context: context)
    }

    private func withReminderStatus(_ result: V2ToolExecutionResult) async -> V2ToolExecutionResult {
        guard result.toolID == "core.tasks.schedule", result.state == .applied,
              let receipt = engine.snapshot.scheduleReceipts.first(where: { $0.requestID == result.operationID }),
              let status = await reminderSummary(for: receipt) else { return result }
        return .init(toolID: result.toolID, state: result.state, operationID: result.operationID,
            idempotencyKey: result.idempotencyKey, summary: result.summary + "\n" + status,
            entityReferences: result.entityReferences, undoReference: result.undoReference, traceID: result.traceID,
            assistantRequestID: result.assistantRequestID, callOrdinal: result.callOrdinal,
            argumentsJSON: result.argumentsJSON, modelCallID: result.modelCallID,
            submittedText: result.submittedText, observation: (result.observation ?? result.summary) + "\n本机系统核验：" + status)
    }

    private func didExecuteTool(_ result: V2ToolExecutionResult) {
        if result.toolID.hasPrefix("core.tasks.") {
            highlightedScheduleIDs = result.state == .applied ? Set(result.entityReferences) : []
        }
        refreshProjection(at: Date())
        if result.state == .applied, result.toolID == "core.tasks.schedule",
           let receipt = engine.snapshot.scheduleReceipts.first(where: { $0.requestID == result.operationID }) {
            refreshScheduleReminders(receipt, at: Date(), requestPermission: true)
        }
        V2UsageTrace.shared.record(.init(kind: result.state == .applied ? .commandApplied : result.state == .pendingConfirmation ? .commandProposed : result.state == .undone ? .commandUndone : .commandBlocked,
            source: .assistant, operationID: result.operationID,
            moduleID: result.toolID.split(separator: ".").prefix(2).joined(separator: "."),
            commandID: result.toolID, traceID: result.traceID))
        Task { [weak self] in await self?.drainModuleOutbox() }
    }
}
