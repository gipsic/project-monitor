import AppKit
import SwiftUI

struct SpaceView: View {
    @ObservedObject var space: SpaceStore
    let running: [String]
    var preview: (projects: [String], places: [StoragePlace])?
    @State private var projects: [String] = []
    @State private var places: [StoragePlace] = []
    @State private var allProjects = false

    // Written out because older Swift versions make the generated one private.
    init(space: SpaceStore, running: [String], preview: (projects: [String], places: [StoragePlace])? = nil) {
        self.space = space
        self.running = running
        self.preview = preview
    }

    private func order(_ a: String, _ b: String) -> Bool {
        let x = space.sizes[a]?.own ?? 0, y = space.sizes[b]?.own ?? 0
        return x == y ? a < b : x > y
    }

    var body: some View {
        let projects = (preview?.projects ?? projects).sorted(by: order)
        let places = (preview?.places ?? places).sorted { order($0.path, $1.path) }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button(space.waiting.isEmpty ? L("วัดทั้งหมด", "Measure all") : L("กำลังวัด เหลือ \(space.waiting.count)", "Measuring, \(space.waiting.count) left")) {
                    space.measure(places.map { $0.path } + projects)
                }.disabled(!space.waiting.isEmpty)
                Spacer()
            }.controlSize(.small).padding(.bottom, 4)
            Text(L("\"ได้คืน\" คือพื้นที่ที่ได้กลับมาอย่างน้อยถ้าลบ ไม่นับส่วนที่แชร์กับไฟล์อื่น app นี้ไม่ลบไฟล์ให้ และ macOS อาจถามสิทธิ์ก่อนอ่านบาง folder",
                   "\"Freeable\" is the least space you get back by deleting, without parts shared with other files. This app never deletes files. macOS may ask before some folders are read."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)

            header(L("ที่เก็บของเครื่องมือ dev (มักอยู่ใน System Data)", "Developer tools (mostly System Data)"))
            ForEach(places) { p in row(p.name, p.path, p.hint) }
            header(L("โปรเจกต์", "Projects")).padding(.top, 10)
            ForEach(projects.prefix(allProjects ? projects.count : 10), id: \.self) { row(($0 as NSString).lastPathComponent, $0, nil) }
            if projects.count > 10 {
                Button(allProjects ? L("แสดงน้อยลง", "Show less") : L("แสดงทั้งหมด \(projects.count) รายการ", "Show all \(projects.count)")) { allProjects.toggle() }
                    .buttonStyle(.link).font(.caption).padding(.top, 4)
            }
        }
        .onAppear {
            guard preview == nil else { return }
            self.projects = SpaceStore.projects(running: running)
            self.places = StoragePlace.all()
        }
    }

    private func header(_ t: String) -> some View {
        HStack(spacing: 0) {
            Text(t)
            Spacer()
            Text(L("ขนาดไฟล์", "File size")).frame(width: 74, alignment: .trailing)
            Text(L("ได้คืน", "Freeable")).frame(width: 74, alignment: .trailing)
        }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 2)
    }

    private func row(_ name: String, _ path: String, _ hint: String?) -> some View {
        HStack(spacing: 8) {
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: { Image(systemName: "folder") }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help(L("เปิดใน Finder", "Show in Finder")).accessibilityLabel(L("เปิด \(name) ใน Finder", "Show \(name) in Finder"))
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1)
                Text(hint ?? (path as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }.help(path)
            Spacer(minLength: 8)
            if space.waiting.contains(path) {
                Text(L("กำลังวัด", "Measuring")).font(.caption).foregroundStyle(.secondary)
            } else if let s = space.sizes[path] {
                HStack(spacing: 0) {
                    Text(size(s.total)).foregroundStyle(.secondary).frame(width: 74, alignment: .trailing)
                    Text(size(s.own)).frame(width: 74, alignment: .trailing)
                }.font(.callout).monospacedDigit()
            } else {
                if space.failed.contains(path) { Text(L("อ่านไม่ได้", "Cannot read")).font(.caption).foregroundStyle(.secondary) }
                Button(L("วัด", "Measure")) { space.measure([path]) }.buttonStyle(.link).font(.caption)
            }
        }.padding(.vertical, 4)
    }
}
