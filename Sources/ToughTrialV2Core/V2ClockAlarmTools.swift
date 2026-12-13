import Foundation

public enum V2ClockAlarmTools {
    public static let createID = "core.assistant.clockAlarm"
    public static let shortcutName = "Tough Trial Clock v1"
    public static let installURL = URL(string: "https://www.icloud.com/shortcuts/d4db234f88654ef8856fa35d1948daaa")!
    public static let descriptor = V2ToolDescriptor(id: createID, moduleID: "core.assistant", title: "时钟闹钟",
        purpose: "在当前 iPhone 自带的时钟 App 创建一次性闹钟。通过专用快捷指令执行；收到实际回执后才算创建。用户说几分钟后时传 minutesFromNow，由手机计算，不询问当前时间。指定钟点使用 day/time。两种时间方式互斥。只支持下一次该钟点，重复及更远日期不支持。修改/删除/查看请到时钟，不用旧 AlarmKit 工具冒充。",
        inputSchema: .init(fields: [
            .init(id: "title", label: "闹钟名称", type: .text, maxLength: 80),
            .init(id: "minutesFromNow", label: "从现在起多少分钟，1至1439整数", type: .integer),
            .init(id: "day", label: "当地日期 YYYY-MM-DD", type: .date),
            .init(id: "time", label: "当地24小时钟点 HH:mm", type: .text, maxLength: 5)
        ]))

    public static func date(arguments: V2ToolArguments, now: Date, timeZone: TimeZone) throws -> Date {
        if let minutes = arguments.integer("minutesFromNow") {
            guard (1...1439).contains(minutes), arguments.string("day") == nil, arguments.string("time") == nil else {
                throw V2AlarmTools.ValidationError("请只指定分钟数（1至1439），或一个明确钟点。")
            }
            return Date(timeIntervalSince1970: ceil((now.timeIntervalSince1970 + Double(minutes * 60)) / 60) * 60)
        }
        let value = try V2AlarmTools.date(day: arguments.string("day"), time: arguments.string("time"), now: now, timeZone: timeZone)
        let next = try V2AlarmTools.date(day: nil, time: arguments.string("time"), now: now, timeZone: timeZone)
        guard value == next else {
            throw V2AlarmTools.ValidationError("时钟闹钟只能设置下一次这个钟点；这个日期会导致提前响铃，所以没有创建。")
        }
        return value
    }

    public static func time(_ date: Date, timeZone: TimeZone) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone; f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    public static func runURL(time: String, title: String, token: String) throws -> URL {
        let payload = try JSONSerialization.data(withJSONObject: ["time": time, "title": title, "receipt": "TT_CLOCK_CREATED_V1:" + token], options: [.sortedKeys])
        var url = URLComponents(); url.scheme = "shortcuts"; url.host = "x-callback-url"; url.path = "/run-shortcut"
        url.queryItems = [URLQueryItem(name: "name", value: shortcutName), .init(name: "input", value: "text"),
            .init(name: "text", value: String(decoding: payload, as: UTF8.self))]
        for status in ["success", "cancel", "error"] {
            var callback = URLComponents(); callback.scheme = "toughtrial"; callback.host = "clock-alarm"; callback.path = "/" + status
            callback.queryItems = [.init(name: "token", value: token)]
            url.queryItems?.append(.init(name: "x-" + status, value: callback.url!.absoluteString))
        }
        return url.url!
    }
}
