import AppKit
import SwiftUI

struct AgentView: View {
    let snap: Snapshot
    @ObservedObject var usage: UsageStore
    @AppStorage("usageGrouping") private var grouping = 0
    @State private var open: Set<String>
    @State private var all = false
    @State private var settingReset = false

    init(snap: Snapshot, usage: UsageStore, open: Set<String> = []) {
        self.snap = snap
        self.usage = usage
        _open = State(initialValue: open)
    }

    /// claude-usage also knows the reset times, so it goes first.
    private var shownLimits: [ClaudeLimit] { snap.claudeUsageRunning && !snap.limits.isEmpty ? snap.limits : usage.limits }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            limits
            usageList
            HStack(spacing: 0) {
                Text(L("Agent ที่รันอยู่", "Running agents"))
                Spacer()
                Text("CPU").frame(width: 44, alignment: .trailing)
                Text("RAM").frame(width: 66, alignment: .trailing)
                Text("Disk I/O").frame(width: 74, alignment: .trailing)
            }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 14)
            Text(L("รวม process ที่ agent สั่งรัน เช่น test และ build", "Includes the processes an agent started, such as tests and builds"))
                .font(.caption).foregroundStyle(.secondary).padding(.bottom, 4)
            if snap.agents.isEmpty {
                Text(L("ไม่มี agent ที่รันอยู่", "No agent is running")).font(.caption).foregroundStyle(.secondary).padding(.vertical, 4)
            }
            ForEach(snap.agents.sorted { abs($0.cpu - $1.cpu) > 0.003 ? $0.cpu > $1.cpu : $0.mem > $1.mem }) { a in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(a.title.isEmpty ? a.agent : "\(a.agent): \(a.title)").lineLimit(1)
                        Text(a.busiest.isEmpty ? a.project : L("\(a.project), ใช้มากสุด: \(a.busiest)", "\(a.project), busiest: \(a.busiest)"))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 0) {
                        Text(pct(a.cpu)).frame(width: 44, alignment: .trailing)
                        Text(size(a.mem)).frame(width: 66, alignment: .trailing)
                        Text(rate(a.io)).frame(width: 74, alignment: .trailing)
                    }.font(.callout).monospacedDigit()
                }.padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder private var limits: some View {
        if !shownLimits.isEmpty {
            HStack {
                Text(L("Claude limit", "Claude limits")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if snap.claudeUsageRunning {
                    Button(L("เปิด claude-usage", "Open claude-usage")) { NSWorkspace.shared.open(ClaudeUsage.dashboard) }
                        .buttonStyle(.link).font(.caption)
                }
            }
            ForEach(shownLimits) { l in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(l.label)
                        Spacer()
                        Text(note(l)).font(.caption).foregroundStyle(.secondary)
                        Text(l.known ? "\(Int(l.used.rounded()))%" : "?").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.quaternary).frame(height: 5)
                            Capsule().fill(l.used >= 90 ? .red : l.runsOutAt != nil || l.used >= 75 ? .orange : Color.accentColor)
                                .frame(width: max(4, g.size.width * min(1, l.used / 100)), height: 5).opacity(l.known ? 1 : 0)
                            if let pace = l.pace {
                                // Where the window is now. The outline keeps it visible on the filled part.
                                RoundedRectangle(cornerRadius: 1).fill(.primary).frame(width: 2, height: 13)
                                    .background(RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: .windowBackgroundColor)).padding(-1))
                                    .offset(x: min(max(0, g.size.width * pace / 100 - 1), g.size.width - 2))
                            }
                        }.frame(height: g.size.height)
                    }.frame(height: 13)
                    if l.pace != nil, !l.stale {
                        HStack(spacing: 6) {
                            if let p = l.position() { Text(p).foregroundStyle(.secondary) }
                            if let lead = l.lead { Text(paceText(lead)).foregroundStyle(lead > 0 ? .orange : lead < 0 ? .green : .secondary) }
                            Spacer()
                            Text(measured(l)).foregroundStyle(.secondary)
                        }.font(.caption).monospacedDigit()
                    }
                }.padding(.vertical, 4)
            }
            if !snap.claudeUsageRunning, !usage.live {
                HStack(spacing: 4) {
                    Text(usage.signedOut ? L("ดูค่าสด: รัน claude auth login ใน Terminal", "For live numbers, run claude auth login in Terminal")
                         : L("% จาก Claude desktop app", "Shares come from the Claude desktop app"))
                    Spacer()
                    Button(usage.weekly == nil ? L("ตั้งเวลา reset รายสัปดาห์", "Set the weekly reset") : L("แก้เวลา reset รายสัปดาห์", "Change the weekly reset")) { settingReset.toggle() }
                        .buttonStyle(.link)
                }.font(.caption).foregroundStyle(.secondary)
                if settingReset {
                    HStack {
                        Picker(L("วัน", "Day"), selection: Binding(get: { (usage.weekly ?? 0) / 1440 }, set: { usage.weekly = $0 * 1440 + (usage.weekly ?? 0) % 1440 })) {
                            ForEach(0..<7, id: \.self) { Text(weekdays[$0]).tag($0) }
                        }
                        DatePicker(L("เวลา", "Time"), selection: Binding(
                            get: { Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double((usage.weekly ?? 0) % 1440) * 60) },
                            set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                                   usage.weekly = (usage.weekly ?? 0) / 1440 * 1440 + (c.hour ?? 0) * 60 + (c.minute ?? 0) }), displayedComponents: .hourAndMinute)
                    }.labelsHidden().controlSize(.small)
                    Text(L("ดูวันและเวลาได้ที่ Settings > Usage ใน Claude", "Claude shows the day and time in Settings > Usage")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func paceText(_ lead: Int) -> String {
        if lead == 0 { return L("ตรงตาม pace", "On pace") }
        return lead > 0 ? L("เร็วกว่า pace \(lead) จุด", "\(lead) pts ahead of pace") : L("ช้ากว่า pace \(-lead) จุด", "\(-lead) pts behind pace")
    }

    private func note(_ l: ClaudeLimit) -> String {
        if l.pace == nil, l.asOf != nil { return measured(l) }
        if l.stale { return L("ข้อมูลเก่า", "Out of date") }
        if let out = l.runsOutAt, out > Date() { return L("จะเต็มใน \(left(out))", "Full in \(left(out))") }
        let about = l.estimated ? "~" : ""
        return l.resetsAt.map { L("reset ใน \(about)\(left($0))", "Resets in \(about)\(left($0))") } ?? ""
    }

    private var weekdays: [String] {
        L("th", "en") == "th" ? ["อาทิตย์", "จันทร์", "อังคาร", "พุธ", "พฤหัสบดี", "ศุกร์", "เสาร์"]
            : ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    }

    /// When the share was measured, if that is not now.
    private func measured(_ l: ClaudeLimit) -> String {
        guard l.known else { return L("ยังไม่มีค่า % ของรอบนี้", "No share for this window yet") }
        guard let at = l.asOf else { return "" }
        let m = max(0, Int(-at.timeIntervalSinceNow / 60))
        if usage.live, m < 2 { return L("ค่าสด", "Live") }
        return m < 60 ? L("วัดเมื่อ \(m) นาทีก่อน", "Measured \(m) min ago") : L("วัดเมื่อ \(m / 60) ชม. ก่อน", "Measured \(m / 60) h ago")
    }

    private func left(_ d: Date) -> String {
        let m = max(0, Int(d.timeIntervalSinceNow / 60))
        return m >= 1440 ? "\(m / 1440)d \(m % 1440 / 60)h" : "\(m / 60)h \(m % 60)m"
    }

    private var usageList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("Claude ใช้ไปกับอะไร", "What Claude was used on")).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 14).padding(.bottom, 6)
            HStack {
                Picker(L("ช่วงเวลา", "Period"), selection: $usage.hours) {
                    Text(L("5 ชม.", "5 h")).tag(5)
                    Text(L("24 ชม.", "24 h")).tag(24)
                    Text(L("7 วัน", "7 d")).tag(168)
                    Text(L("30 วัน", "30 d")).tag(720)
                }
                Picker(L("แยกตาม", "Group by"), selection: $grouping) {
                    Text(L("โปรเจกต์", "Project")).tag(0)
                    Text("Session").tag(1)
                    Text("Model").tag(2)
                }
            }.pickerStyle(.segmented).labelsHidden().controlSize(.small).padding(.bottom, 6)
            if let p = usage.progress {
                ProgressView(value: p) { Text(L("กำลังอ่านประวัติ session", "Reading session history")).font(.caption).foregroundStyle(.secondary) }.padding(.bottom, 6)
            }
            if let r = usage.report {
                if r.tokens == 0 {
                    if usage.progress == nil { Text(L("ไม่มี usage ของ Claude Code ในช่วงนี้", "No Claude Code usage in this period")).font(.caption).foregroundStyle(.secondary) }
                } else {
                    HStack(spacing: 0) {
                        Text(L("รวม $\(money(r.cost)) เป็นของ subagent \(pct(r.subagentCost / max(r.cost, 0.01)))", "$\(money(r.cost)) in total, \(pct(r.subagentCost / max(r.cost, 0.01))) by subagents"))
                        Spacer()
                        Text(L("สัดส่วน", "Share")).frame(width: 50, alignment: .trailing)
                        Text("Token").frame(width: 60, alignment: .trailing)
                        Text(L("ราคา API", "API price")).frame(width: 66, alignment: .trailing)
                    }.font(.caption).foregroundStyle(.secondary).padding(.bottom, 2)
                    let list = grouping == 0 ? r.byProject : grouping == 1 ? r.bySession : r.byModel
                    ForEach(list.prefix(all ? list.count : 8)) { i in
                        Button { if open.remove(i.id) == nil { open.insert(i.id) } } label: { usageRow(i, r, open.contains(i.id) ? "chevron.down" : "chevron.right") }
                            .buttonStyle(.plain).accessibilityHint(L("แสดงรายละเอียด", "Shows details"))
                        if open.contains(i.id) {
                            ForEach(i.children.prefix(12)) { usageRow($0, r, nil).foregroundStyle(.secondary) }
                            if i.children.count > 12 {
                                Text(L("และอีก \(i.children.count - 12) รายการ", "and \(i.children.count - 12) more")).font(.caption).foregroundStyle(.secondary).padding(.leading, 28)
                            }
                        }
                    }
                    if list.count > 8 {
                        Button(all ? L("แสดงน้อยลง", "Show less") : L("แสดงทั้งหมด \(list.count) รายการ", "Show all \(list.count)")) { all.toggle() }
                            .buttonStyle(.link).font(.caption).padding(.top, 2)
                    }
                    Text(L("นับเฉพาะ Claude Code ในเครื่องนี้ ราคาคือถ้าจ่ายตาม API ไม่ใช่ยอดที่ถูกเก็บจริงใน plan รายเดือน",
                           "Claude Code on this Mac only. The price is what the API would charge, not what a subscription plan bills.")
                         + (r.unpriced ? L(" บาง model ยังไม่มีราคา (*)", " Some models have no known price (*).") : ""))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                }
            }
        }
    }

    private func usageRow(_ i: UsageItem, _ r: UsageReport, _ icon: String?) -> some View {
        HStack(spacing: 0) {
            Image(systemName: icon ?? "chevron.right").font(.caption2).foregroundStyle(.secondary).frame(width: 14).opacity(icon == nil ? 0 : 1)
            Text(i.name + (i.unpriced ? " *" : "")).lineLimit(1).help(i.name).padding(.leading, icon == nil ? 14 : 0)
            Spacer(minLength: 8)
            Text(pct(i.cost / max(r.cost, 0.01))).frame(width: 50, alignment: .trailing)
            Text(tokens(i.tokens)).foregroundStyle(.secondary).frame(width: 60, alignment: .trailing)
            Text("$" + money(i.cost)).foregroundStyle(.secondary).frame(width: 66, alignment: .trailing)
        }.font(.callout).monospacedDigit().padding(.vertical, 3).contentShape(Rectangle())
    }

    private func money(_ v: Double) -> String { String(format: v < 10 ? "%.2f" : "%.0f", v) }
    private func tokens(_ n: Int) -> String {
        n >= 1_000_000_000 ? String(format: "%.1fB", Double(n) / 1e9) : n >= 1_000_000 ? String(format: "%.0fM", Double(n) / 1e6) : "\(n / 1000)K"
    }
}
