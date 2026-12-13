import Foundation

public enum V2AlarmTools {
    public static let manageID = "core.assistant.alarm"
    public static let listID = "core.assistant.alarms"
    public static let descriptors: [V2ToolDescriptor] = [
        .init(id: manageID, moduleID: "core.assistant", title: "旧版 Tough Trial 闹钟",
            purpose: "仅管理旧版 Tough Trial 自有 AlarmKit 闹钟，不是 iPhone 时钟条目；新建默认使用 clockAlarm。此旧工具支持 AlarmKit 闹钟（不是通知或任务）。action=create/update/cancel。仅一次性闹钟。日期 YYYY-MM-DD，时间 HH:mm（24小时）。无日期用下一次指定钟点；早晚含糊先追问；明确已过时间不改成明天。update/cancel 必须先查询 alarms，使用其 reference；多个匹配先问用户。重复请求不得再次创建。",
            inputSchema: .init(fields: [
                .init(id: "action", label: "操作", type: .enumID, required: true, enumValues: ["create", "update", "cancel"]),
                .init(id: "title", label: "闹钟名称；无事项可用闹钟", type: .text, maxLength: 80),
                .init(id: "day", label: "当地日期 YYYY-MM-DD", type: .date),
                .init(id: "time", label: "当地24小时钟点 HH:mm", type: .text, maxLength: 5),
                .init(id: "reference", label: "查询返回的闹钟 reference", type: .recordReference, maxLength: 80)
            ]), canUndo: true),
        .init(id: listID, moduleID: "core.assistant", title: "查看闹钟",
            purpose: "查询 Tough Trial 在本机设置的闹钟和系统实际状态；修改/取消前查询引用。不包含苹果时钟或其他应用的闹钟。",
            inputSchema: .init(fields: []), readOnly: true)
    ]

    public static func date(day: String?, time: String?, now: Date, timeZone: TimeZone) throws -> Date {
        guard let time, time.range(of: #"^([01][0-9]|2[0-3]):[0-5][0-9]$"#, options: .regularExpression) != nil else {
            throw ValidationError("请说明闹钟的具体时间和早晚，例如明天早上 7:30。")
        }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar; formatter.timeZone = timeZone; formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.isLenient = false
        let dateOnly = DateFormatter(); dateOnly.locale = formatter.locale; dateOnly.calendar = calendar
        dateOnly.timeZone = timeZone; dateOnly.dateFormat = "yyyy-MM-dd"
        let day = day?.isEmpty == false ? day : nil
        let input = "\(day ?? dateOnly.string(from: now)) \(time)"
        guard var value = formatter.date(from: input), formatter.string(from: value) == input else {
            throw ValidationError("这个日期或钟点无效，请重新指定。")
        }
        if value <= now, day == nil {
            let next = calendar.date(byAdding: .day, value: 1, to: now)!
            guard let tomorrow = formatter.date(from: dateOnly.string(from: next) + " " + time),
                  formatter.string(from: tomorrow) == dateOnly.string(from: next) + " " + time else {
                throw ValidationError("该钟点遇到时区转换，请指定有效日期和时间。")
            }
            value = tomorrow
        }
        guard value > now else { throw ValidationError("指定的闹钟时间已经过去，请给一个未来时间。") }
        return value
    }

    public struct ValidationError: LocalizedError {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }
}
