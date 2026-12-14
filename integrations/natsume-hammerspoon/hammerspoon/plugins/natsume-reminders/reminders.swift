// 夏目读写提醒事项：用系统的 EventKit（提醒事项 App 自己用的那套），不打开提醒事项 App。
// 包成一个没有窗口、不进 Dock 的小 .app（reminders.lua 现编现用），由 Hammerspoon 用 open -W -g -n 起：
// 这样系统把它当独立的 App 问权限（Hammerspoon 自己的 Info.plist 没有提醒事项的说明，直接跑会被拒）。
// 用法：
//   today --out 路径                         今天到期 + 已过期 + 没日期的未完成项，附列表名和默认列表
//   add --title 名字 [--due "YYYY-MM-DD HH:MM" 或 "YYYY-MM-DD"] [--list 列表名] --out 路径
//   events --out 路径                        日历里今天和明天还没结束的日程（启动器置顶下一节课、「日程」命令用），
//                                            附会议链接（Zoom、Teams、Google Meet、腾讯会议，从网址、地点、备注里找）
//   addEvent --title 名字 --start "YYYY-MM-DD HH:MM" 或 "YYYY-MM-DD"（全天） [--minutes 多长，默认 60]
//            [--alert 提前几分钟提醒，默认 10，-1 不加] [--location 地点] --out 路径      在默认日历里建一个日程（11-07 晚）
//   auth [--request] [--entity events|reminders] --out 路径              查询权限；传 --request 时请求尚未授予的日历和提醒事项权限
//   complete --id 待办的 id --out 路径        把这条待办标成完成（id 是 today 给的 calendarItemIdentifier；#180 待办卡的「完成」）。
//            [--due 截止时间（秒）]            已经是完成的也算成功（{ok:true, already:true}）；找不到（删了）是 notfound；
//                                            给了 --due 而现在的截止时间对不上（改了期、重复的到了下一次）是 changed，不标
// 结果写成一个 JSON 文件：{ok:true, …} 或 {ok:false, error:"denied" / "nolist" / "bad" / "notfound" / "changed" / "save", detail}
import EventKit
import Foundation

let args = CommandLine.arguments
func arg(_ k: String) -> String? {
  guard let i = args.firstIndex(of: k), i + 1 < args.count else { return nil }
  return args[i + 1]
}
let outPath = arg("--out") ?? "/dev/stdout"
func finish(_ obj: [String: Any]) -> Never {
  if let d = try? JSONSerialization.data(withJSONObject: obj) { try? d.write(to: URL(fileURLWithPath: outPath)) }
  exit(0)
}
// 第一次要等用户点「允许」，最多等 90 秒；别的情况几百毫秒就完
DispatchQueue.global().asyncAfter(deadline: .now() + 90) { finish(["ok": false, "error": "timeout"]) }

let command = args.dropFirst().first(where: { !$0.hasPrefix("-") }) ?? ""
let store = EKEventStore()
func requestAccess(to entity: EKEntityType) -> Bool {
  let sem = DispatchSemaphore(value: 0)
  var granted = false
  let complete: EKEventStoreRequestAccessCompletionHandler = { value, _ in
    granted = value
    sem.signal()
  }
  if #available(macOS 14, *) {
    if entity == .event {
      store.requestFullAccessToEvents(completion: complete)
    } else {
      store.requestFullAccessToReminders(completion: complete)
    }
  } else {
    store.requestAccess(to: entity, completion: complete)
  }
  sem.wait()
  return granted
}

func permission(_ entity: EKEntityType) -> String {
  let status = EKEventStore.authorizationStatus(for: entity)
  if #available(macOS 14, *) {
    if status == .fullAccess { return "full" }
    if status == .writeOnly { return "write" }
  } else if status == .authorized { return "full" }
  switch status {
  case .denied: return "denied"
  case .restricted: return "restricted"
  case .notDetermined: return "undetermined"
  default: return "unknown"
  }
}

if command == "auth" {
  let selected = arg("--entity")
  var requests = 0
  for (name, entity) in [("events", EKEntityType.event), ("reminders", .reminder)] {
    if let selected = selected, name != selected { continue }
    let state = permission(entity)
    if args.contains("--request") && (state == "undetermined" || state == "write") {
      requests += 1
      _ = requestAccess(to: entity)
    }
  }
  finish(["ok": true, "requests": requests, "events": permission(.event), "reminders": permission(.reminder)])
}

// 仅写入时 events(matching:) 本身也可能触发升级提示，先检查权限再访问数据。
let entity: EKEntityType = command == "events" || command == "addEvent" ? .event : .reminder
let state = permission(entity)
if state != "full" && !(command == "addEvent" && state == "write") {
  finish(["ok": false, "error": "denied", "detail": state])
}
let sem = DispatchSemaphore(value: 0)

let cal = Calendar.current

// 会议链接：先看日程自带的网址，再看地点、备注（遇到空白和中文标点就算链接到头了）
let meetRe = try! NSRegularExpression(pattern: "https://[^\\s<>\"'，。；、）】」]*(zoom\\.us|zoom\\.com\\.cn|teams\\.microsoft\\.com|teams\\.live\\.com|meet\\.google\\.com|meeting\\.tencent\\.com|voovmeeting\\.com)[^\\s<>\"'，。；、）】」]*", options: [.caseInsensitive])
func meetLink(_ e: EKEvent) -> (String, String)? {
  for s in [e.url?.absoluteString, e.location, e.notes] {
    guard let s = s, let m = meetRe.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range, in: s) else { continue }
    let link = String(s[r]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;)）】>"))
    let l = link.lowercased()
    let kind = l.contains("zoom") ? "Zoom" : l.contains("teams") ? "Teams" : l.contains("meet.google") ? "Google Meet" : "腾讯会议"
    return (link, kind)
  }
  return nil
}

if command == "events" {
  let now = Date()
  let start = cal.startOfDay(for: now)
  let end = cal.date(byAdding: .day, value: 2, to: start)!
  var items: [[String: Any]] = []
  for e in store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil)) {
    // 全天的按它自己时区的日期换成本机那天 0 点到第二天 0 点（订阅的节假日日历按 UTC 存，不换的话在 +8 区是早 8 点到次日早 8 点）
    var st = e.startDate!, en = e.endDate!
    if e.isAllDay {
      var tc = Calendar(identifier: .gregorian); tc.timeZone = e.timeZone ?? cal.timeZone
      let day = { (d: Date) in cal.date(from: tc.dateComponents([.year, .month, .day], from: d))! }
      st = day(e.startDate); en = cal.date(byAdding: .day, value: 1, to: day(e.endDate))!
    }
    if en <= now || e.status == .canceled { continue }
    var o: [String: Any] = ["id": e.eventIdentifier ?? "", "title": e.title ?? "", "cal": e.calendar?.title ?? "",
      "start": Int(st.timeIntervalSince1970), "end": Int(en.timeIntervalSince1970), "allDay": e.isAllDay]
    if let loc = e.location, !loc.isEmpty { o["loc"] = loc }
    if let m = meetLink(e) { o["link"] = m.0; o["linkKind"] = m.1 }
    items.append(o)
  }
  items.sort { ($0["start"] as! Int) < ($1["start"] as! Int) }
  finish(["ok": true, "items": items])
}

func stamp(_ c: DateComponents?) -> (Date, Bool)? {
  guard let c = c, let d = cal.date(from: c) else { return nil }
  return (d, c.hour == nil)
}

switch command {
case "today":
  let lists = store.calendars(for: .reminder)
  let defaultList = store.defaultCalendarForNewReminders()
  let now = Date()
  let startOfToday = cal.startOfDay(for: now)
  let endOfToday = cal.date(byAdding: .day, value: 1, to: startOfToday)!
  var items: [[String: Any]] = []
  store.fetchReminders(matching: store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)) { rs in
    guard let reminders = rs else {
      let state = permission(.reminder)
      finish(["ok": false, "error": state == "full" ? "read" : "denied", "detail": state])
    }
    for r in reminders {
      var o: [String: Any] = ["id": r.calendarItemIdentifier, "title": r.title ?? "", "list": r.calendar?.title ?? ""]
      if let (d, allDay) = stamp(r.dueDateComponents) {
        if d >= endOfToday { continue }
        o["due"] = Int(d.timeIntervalSince1970)
        o["allDay"] = allDay
        o["overdue"] = allDay ? d < startOfToday : d < now
      }
      items.append(o)
    }
    sem.signal()
  }
  sem.wait()
  finish(["ok": true, "items": items, "lists": lists.map { $0.title }, "default": defaultList?.title ?? ""])

case "addEvent":
  guard let title = arg("--title"), !title.trimmingCharacters(in: .whitespaces).isEmpty else { finish(["ok": false, "error": "bad", "detail": "没有标题"]) }
  guard let startText = arg("--start"), !startText.isEmpty else { finish(["ok": false, "error": "bad", "detail": "没有开始时间"]) }
  guard let calendar = store.defaultCalendarForNewEvents else { finish(["ok": false, "error": "nolist", "detail": "没有默认日历"]) }
  let f = DateFormatter()
  f.locale = Locale(identifier: "en_US_POSIX")
  f.timeZone = .current
  let e = EKEvent(eventStore: store)
  e.title = title
  e.calendar = calendar
  f.dateFormat = "yyyy-MM-dd HH:mm"
  if let d = f.date(from: startText) {
    e.startDate = d
    e.endDate = d.addingTimeInterval(Double(Int(arg("--minutes") ?? "") ?? 60) * 60)
  } else {
    f.dateFormat = "yyyy-MM-dd"
    guard let d = f.date(from: startText) else { finish(["ok": false, "error": "bad", "detail": "时间看不懂：\(startText)"]) }
    e.isAllDay = true
    e.startDate = d
    e.endDate = cal.date(byAdding: .day, value: 1, to: d)!
  }
  if let loc = arg("--location"), !loc.isEmpty { e.location = loc }
  let alert = Int(arg("--alert") ?? "") ?? 10
  if alert >= 0 && !e.isAllDay { e.addAlarm(EKAlarm(relativeOffset: Double(-alert * 60))) }
  do { try store.save(e, span: .thisEvent, commit: true) } catch { finish(["ok": false, "error": "save", "detail": "\(error)"]) }
  finish(["ok": true, "access": state, "id": e.calendarItemIdentifier, "calendar": calendar.title,
          "start": Int(e.startDate.timeIntervalSince1970), "end": Int(e.endDate.timeIntervalSince1970), "allDay": e.isAllDay])

case "add":
  guard let title = arg("--title"), !title.trimmingCharacters(in: .whitespaces).isEmpty else { finish(["ok": false, "error": "bad", "detail": "没有标题"]) }
  let r = EKReminder(eventStore: store)
  r.title = title
  var fellBack = false
  if let name = arg("--list"), !name.isEmpty {
    let lists = store.calendars(for: .reminder)
    if let c = lists.first(where: { $0.title == name }) ?? lists.first(where: { $0.title.contains(name) || name.contains($0.title) }) { r.calendar = c }
    else { fellBack = true }
  }
  if r.calendar == nil { r.calendar = store.defaultCalendarForNewReminders() }
  if r.calendar == nil { finish(["ok": false, "error": "nolist"]) }
  if let due = arg("--due"), !due.isEmpty {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = .current
    f.dateFormat = "yyyy-MM-dd HH:mm"
    if let d = f.date(from: due) {
      r.dueDateComponents = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
      r.addAlarm(EKAlarm(absoluteDate: d))       // 带时间的才响：和在 App 里设时间一样
    } else {
      f.dateFormat = "yyyy-MM-dd"
      guard let d = f.date(from: due) else { finish(["ok": false, "error": "bad", "detail": "时间看不懂：\(due)"]) }
      r.dueDateComponents = cal.dateComponents([.year, .month, .day], from: d)
    }
  }
  do { try store.save(r, commit: true) } catch { finish(["ok": false, "error": "save", "detail": "\(error)"]) }
  finish(["ok": true, "id": r.calendarItemIdentifier, "list": r.calendar.title, "fellBack": fellBack])

case "complete":
  // detail 里不放 id（待办的标识不进日志、不往外传）
  guard let id = arg("--id"), !id.isEmpty else { finish(["ok": false, "error": "bad", "detail": "没有 id"]) }
  guard let r = store.calendarItem(withIdentifier: id) as? EKReminder else { finish(["ok": false, "error": "notfound"]) }
  if r.isCompleted { finish(["ok": true, "already": true]) }
  // 给了 --due（卡上记的截止时间，today 给的那个秒数）：现在的截止时间对不上就不标（卡开着时改了期、重复的已经跳到下一次，#261 验收）
  if let dueText = arg("--due") {
    let current = stamp(r.dueDateComponents).map { Int($0.0.timeIntervalSince1970) }
    if Int(dueText) == nil || current != Int(dueText) { finish(["ok": false, "error": "changed"]) }
  }
  r.isCompleted = true                                   // EventKit 同时记上完成时间（completionDate）
  do { try store.save(r, commit: true) } catch { finish(["ok": false, "error": "save", "detail": "\(error)"]) }
  finish(["ok": true])

default:
  finish(["ok": false, "error": "bad", "detail": "不认识的命令"])
}
