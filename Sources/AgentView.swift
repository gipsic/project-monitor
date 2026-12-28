import AppKit
import SwiftUI

struct AgentView: View {
    let snap: Snapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            limits
            HStack(spacing: 0) {
                Text(L("Agent ที่รันอยู่", "Running agents"))
                Spacer()
                Text("CPU").frame(width: 44, alignment: .trailing)
                Text("RAM").frame(width: 66, alignment: .trailing)
                Text("Disk I/O").frame(width: 74, alignment: .trailing)
            }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 10)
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
            if !snap.usage.isEmpty { usage }
        }
    }

    @ViewBuilder private var limits: some View {
        if snap.claudeUsageRunning {
            HStack {
                Text(L("Claude limit", "Claude limits")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button(L("เปิด claude-usage", "Open claude-usage")) { NSWorkspace.shared.open(ClaudeUsage.dashboard) }
                    .buttonStyle(.link).font(.caption)
            }
            ForEach(snap.limits) { l in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(l.label)
                        Spacer()
                        Text(note(l)).font(.caption).foregroundStyle(.secondary)
                        Text("\(Int(l.used.rounded()))%").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.quaternary).frame(height: 5)
                            Capsule().fill(l.used >= 90 ? .red : l.runsOutAt != nil || l.used >= 75 ? .orange : Color.accentColor)
                                .frame(width: max(4, g.size.width * min(1, l.used / 100)), height: 5)
                            if let pace = l.pace {
                                // Where the window is now. The outline keeps it visible on the filled part.
                                RoundedRectangle(cornerRadius: 1).fill(.primary).frame(width: 2, height: 13)
                                    .background(RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: .windowBackgroundColor)).padding(-1))
                                    .offset(x: min(max(0, g.size.width * pace / 100 - 1), g.size.width - 2))
                            }
                        }.frame(height: g.size.height)
                    }.frame(height: 13)
                    if let pace = l.pace, let lead = l.lead, !l.stale {
                        HStack(spacing: 6) {
                            Text(paceText(lead)).foregroundStyle(lead > 0 ? .orange : lead < 0 ? .green : .secondary)
                            Text(L("ใช้ \(Int(l.used.rounded()))% เวลาผ่านไป \(Int(pace.rounded()))%",
                                   "\(Int(l.used.rounded()))% used, \(Int(pace.rounded()))% of the time passed")).foregroundStyle(.secondary)
                        }.font(.caption).monospacedDigit()
                    }
                }.padding(.vertical, 4)
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("เปิด claude-usage เพื่อดู limit และ usage ของ Claude", "Run claude-usage to see Claude limits and usage here"))
                Button(L("วิธีติดตั้ง", "How to install")) { NSWorkspace.shared.open(URL(string: "https://github.com/gipsic/claude-usage")!) }
                    .buttonStyle(.link)
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private func paceText(_ lead: Int) -> String {
        if lead == 0 { return L("ตรงตาม pace", "On pace") }
        return lead > 0 ? L("เร็วกว่า pace \(lead) จุด", "\(lead) pts ahead of pace") : L("ช้ากว่า pace \(-lead) จุด", "\(-lead) pts behind pace")
    }

    private func note(_ l: ClaudeLimit) -> String {
        if l.stale { return L("ข้อมูลเก่า", "Out of date") }
        if let out = l.runsOutAt, out > Date() { return L("จะเต็มใน \(left(out))", "Full in \(left(out))") }
        return l.resetsAt.map { L("reset ใน \(left($0))", "Resets in \(left($0))") } ?? ""
    }

    private func left(_ d: Date) -> String {
        let m = max(0, Int(d.timeIntervalSinceNow / 60))
        return m >= 1440 ? "\(m / 1440)d \(m % 1440 / 60)h" : "\(m / 60)h \(m % 60)m"
    }

    private var usage: some View {
        let total = max(snap.usage.reduce(0) { $0 + $1.cost }, 0.01)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(L("Claude usage 24 ชั่วโมงล่าสุด", "Claude usage, last 24 hours"))
                Spacer()
                Text(L("สัดส่วน", "Share")).frame(width: 60, alignment: .trailing)
                Text(L("ราคา API", "API price")).frame(width: 74, alignment: .trailing)
            }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 12).padding(.bottom, 2)
            ForEach(snap.usage.prefix(10)) { u in
                HStack(spacing: 0) {
                    Text(u.project).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(pct(u.cost / total)).frame(width: 60, alignment: .trailing)
                    Text(String(format: u.cost < 10 ? "$%.2f" : "$%.0f", u.cost)).foregroundStyle(.secondary).frame(width: 74, alignment: .trailing)
                }.font(.callout).monospacedDigit().padding(.vertical, 3)
            }
            Text(L("ราคาถ้าจ่ายตาม API ไม่ใช่ยอดที่ถูกเก็บจริงใน plan รายเดือน", "What the API would charge, not what a subscription plan bills"))
                .font(.caption).foregroundStyle(.secondary).padding(.top, 2)
        }
    }
}
