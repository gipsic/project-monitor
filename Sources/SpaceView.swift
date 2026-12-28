import AppKit
import SwiftUI

struct SpaceView: View {
    @ObservedObject var space: SpaceStore
    @ObservedObject var cleaner: CleanStore
    let running: [String]
    var preview: (projects: [String], places: [StoragePlace])?
    @State private var projects: [String] = []
    @State private var places: [StoragePlace] = []
    @State private var allProjects = false

    // Written out because older Swift versions make the generated one private.
    init(space: SpaceStore, cleaner: CleanStore, running: [String], preview: (projects: [String], places: [StoragePlace])? = nil) {
        self.space = space
        self.cleaner = cleaner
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
            Text(L("\"ได้คืน\" คือพื้นที่ที่ได้กลับมาอย่างน้อยถ้าลบ ทั้ง folder ไม่นับส่วนที่แชร์กับไฟล์อื่น ปุ่ม Clean ย้ายเฉพาะ folder ที่สร้างใหม่ได้ เช่น node_modules ลง Trash และ macOS อาจถามสิทธิ์ก่อนอ่านบาง folder",
                   "\"Freeable\" is the least space you get back by deleting the whole folder, without parts shared with other files. Clean only moves folders that can be recreated, such as node_modules, to the Trash. macOS may ask before some folders are read."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)

            header(L("ที่เก็บของเครื่องมือ dev (มักอยู่ใน System Data)", "Developer tools (mostly System Data)"))
            ForEach(places) { p in row(p.name, p.path, p.hint) }
            header(L("โปรเจกต์", "Projects")).padding(.top, 10)
            ForEach(projects.prefix(allProjects ? projects.count : 10), id: \.self) { p in
                row((p as NSString).lastPathComponent, p, nil, clean: true)
                if cleaner.project == p { cleanList(p) }
            }
            if projects.count > 10 {
                Button(allProjects ? L("แสดงน้อยลง", "Show less") : L("แสดงทั้งหมด \(projects.count) รายการ", "Show all \(projects.count)")) { allProjects.toggle() }
                    .buttonStyle(.link).font(.caption).padding(.top, 4)
            }
        }
        .onAppear {
            guard preview == nil else { return }
            self.projects = SpaceStore.projects(running: running)
            self.places = StoragePlace.all()
            space.measureStale(self.projects, olderThan: 600)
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

    private func row(_ name: String, _ path: String, _ hint: String?, clean: Bool = false) -> some View {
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
            if clean, cleaner.project != path {
                Button("Clean") { cleaner.open(path) }.controlSize(.small).disabled(cleaner.moving)
                    .accessibilityLabel(L("Clean \(name)", "Clean \(name)"))
            }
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

    /// What Clean would move, for the user to check first.
    private func cleanList(_ project: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let items = cleaner.items {
                if items.isEmpty, cleaner.message == nil {
                    Text(L("ไม่มี folder ที่สร้างใหม่ได้ (ดูเฉพาะ folder ที่ Git ignore)", "Nothing to clean. Only folders that Git ignores are listed.")).foregroundStyle(.secondary)
                }
                ForEach(items) { i in
                    Toggle(isOn: Binding(get: { cleaner.chosen.contains(i.path) },
                                         set: { if $0 { cleaner.chosen.insert(i.path) } else { cleaner.chosen.remove(i.path) } })) {
                        HStack {
                            Text(String(i.path.dropFirst(project.count + 1))).lineLimit(1).truncationMode(.middle).help(i.path)
                            Spacer(minLength: 8)
                            Text(size(i.size.own)).monospacedDigit()
                        }
                    }.toggleStyle(.checkbox).disabled(cleaner.moving)
                }
                if items.contains(where: { !$0.suggested }) {
                    Text(L("build output ไม่ได้เลือกไว้ให้ เพราะอาจมีไฟล์ release ที่ยังต้องใช้", "Build output is not selected, because it can hold a release you still need."))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if running.contains(project), !items.isEmpty {
                    Text(L("มี process รันอยู่ในโปรเจกต์นี้ ปิด dev server หรือ build ก่อน", "This project has running processes. Stop dev servers and builds first."))
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let m = cleaner.message { Text(m).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    if !items.isEmpty {
                        let sum = items.filter { cleaner.chosen.contains($0.path) }.reduce(UInt64(0)) { $0 + $1.size.own }
                        Button(cleaner.moving ? L("กำลังย้าย", "Moving") : L("ย้าย \(size(sum)) ลง Trash", "Move \(size(sum)) to Trash")) {
                            cleaner.clean { space.measure([project]) }
                        }.disabled(cleaner.chosen.isEmpty || cleaner.moving)
                    }
                    Button(cleaner.message == nil ? L("ยกเลิก", "Cancel") : L("ปิด", "Close")) { cleaner.close() }.disabled(cleaner.moving)
                }.controlSize(.small)
            } else {
                HStack { ProgressView().controlSize(.small); Text(L("กำลังค้นหา", "Searching")).foregroundStyle(.secondary) }
            }
        }
        .font(.caption).padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5))).padding(.leading, 24).padding(.bottom, 6)
    }
}
