import SwiftUI

func size(_ n: Int64) -> String { n == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
func speed(_ n: Int) -> String { (n < 1000 ? "0 KB" : size(Int64(n))) + "/s" }

struct Root: View {
    @EnvironmentObject var m: Model
    var body: some View {
        VStack(spacing: 0) {
            Header()
            Rectangle().fill(Color.line).frame(height: 3)
            ScrollView {
                Group { if m.settings { Settings() } else { Downloads() } }
                    .padding(.horizontal, 26).padding(.vertical, 24)
            }
        }
        .disabled(sheet)
        .accessibilityHidden(sheet)
        .overlay {
            if sheet {
                ZStack {
                    Color.black.opacity(0.65).contentShape(Rectangle()).onTapGesture {}
                    Group {
                        if let i = m.removing { Remove(item: i) } else if let r = m.reviews.first { Review(review: r).id(r.key) }
                    }
                    .padding(22).frame(maxWidth: 560).boxed(.card, radius: 12).padding(20)
                }
            }
        }
        .background(Color.page)
        .foregroundStyle(Color.ink)
        .font(.system(size: 14))
        .tint(.coral)
        .ignoresSafeArea()
        .dropDestination(for: URL.self) { urls, _ in urls.forEach(m.open); return !urls.isEmpty }
        .onOpenURL(perform: m.open)
        .onAppear(perform: m.applyLook)
    }
    var sheet: Bool { m.removing != nil || !m.reviews.isEmpty }
}

struct Header: View {
    @EnvironmentObject var m: Model
    @Environment(\.colorScheme) var scheme
    var body: some View {
        HStack(spacing: 10) {
            Text("Pull\(Text("box").foregroundStyle(Color.redText))").font(.system(size: 22, weight: .bold)).tracking(-0.6)
            Spacer()
            Button { m.settings = true } label: {
                HStack(spacing: 8) {
                    Circle().fill(m.lock == .on ? Color.mint : m.lock == .off ? .orange : .coral).overlay { Circle().strokeBorder(Color.line, lineWidth: 2) }.frame(width: 12, height: 12)
                    Text(m.lock == .on ? "VPN locked" : m.lock == .off ? "No VPN lock" : "VPN dropped")
                }
            }.buttonStyle(Chunky())
            IconButton(scheme == .dark ? "sun.max" : "moon", scheme == .dark ? "Switch to day" : "Switch to night") { m.look = scheme == .dark ? "Day" : "Night" }
            IconButton("slider.horizontal.3", "Settings") { m.settings.toggle() }
        }
        .padding(.leading, 86).padding(.trailing, 18).frame(height: 60)
    }
}

struct Banner: View {
    let fill: Color, title: String, text: String, button: String, action: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) { Text(title).bold(); Text(text) }.foregroundStyle(Color.onBright)
            Spacer()
            Button(button, action: action).buttonStyle(Chunky(fill: .white, text: .onBright))
        }.padding(14).boxed(fill, radius: 8)
    }
}

struct Downloads: View {
    @EnvironmentObject var m: Model
    @State private var filter = "All"
    @State private var open: String?
    var shown: [PBItem] { m.items.filter { filter == "All" || (filter == "Finished") == ($0.state == .done) } }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if m.lock == .dropped {
                Banner(fill: .coral, title: "Your VPN dropped, so everything stopped.", text: "Downloads resume by themselves when \(m.vpn) is back.", button: "VPN settings") { m.settings = true }.padding(.bottom, 20)
            } else if m.lock == .off {
                Banner(fill: .orange, title: "Peers can see your IP address.", text: "Connect a VPN and lock Pullbox to it.", button: "Set up VPN lock") { m.settings = true }.padding(.bottom, 20)
            }
            if m.items.isEmpty { hero }
            add
            if !m.items.isEmpty {
                HStack(spacing: 8) {
                    ForEach(["All", "Active", "Finished"], id: \.self) { f in
                        Button(f) { filter = f }.buttonStyle(Chunky(fill: filter == f ? .ink : .tan, text: filter == f ? .page : .ink))
                            .accessibilityAddTraits(filter == f ? .isSelected : [])
                    }
                    Spacer()
                    Text(speed(m.items.reduce(0) { $0 + $1.rate })).fontWeight(.semibold).monospacedDigit()
                }.padding(.top, 32).padding(.bottom, 14)
                ForEach(shown, id: \.key) { i in
                    Row(item: i, open: open == i.key) { open = open == i.key ? nil : i.key }.padding(.bottom, 12)
                }
                if shown.isEmpty { Text("Nothing here yet.").foregroundStyle(Color.dim) }
            }
        }
    }
    var hero: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 14) {
                Text("Drop a torrent").font(.system(size: 54, weight: .bold)).tracking(-2.5)
                Text("Paste a link or drop a file. You see what is inside before anything downloads.").font(.system(size: 16)).foregroundStyle(Color.dim).multilineTextAlignment(.center).frame(maxWidth: 420)
            }.frame(maxWidth: .infinity)
            ZStack(alignment: .topTrailing) {
                Star().fill(Color.coral).overlay { Star().stroke(Color.line, style: .init(lineWidth: 3, lineJoin: .round)) }.frame(width: 62, height: 66).padding(.top, 12).padding(.trailing, 14)
                Star().stroke(Color.line, style: .init(lineWidth: 2.5, lineJoin: .round)).frame(width: 24, height: 26)
            }.padding(.leading, 24).accessibilityHidden(true)
        }.padding(.top, 16).padding(.bottom, 32)
    }
    var add: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 18) {
                TextField("Magnet or torrent link", text: $m.link, prompt: Text("magnet:?xt=… or https://….torrent").foregroundStyle(Color.dim))
                    .textFieldStyle(.plain).font(.system(size: 15, weight: .medium)).padding(.horizontal, 14).frame(height: 44)
                    .boxed(.field, shadow: 4).onSubmit(m.fetch)
                Button(m.busy ? "Fetching" : "Fetch", action: m.fetch).buttonStyle(Chunky(main: true)).disabled(m.busy || m.link.isEmpty)
            }
            if let e = m.error, m.reviews.isEmpty { Text(e).fontWeight(.semibold).foregroundStyle(Color.redText) }
            HStack(spacing: 12) {
                Button("Open .torrent file", action: m.openPanel).buttonStyle(Chunky())
                Text("or drop one anywhere in this window").foregroundStyle(Color.dim)
            }
        }.padding(22).boxed(.card, radius: 12, shadow: 8).padding(.trailing, 8)
    }
}

struct Row: View {
    @EnvironmentObject var m: Model
    let item: PBItem, open: Bool, toggle: () -> Void
    var part: Double { item.total > 0 ? min(1, Double(item.completed) / Double(item.total)) : 0 }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(item.name).font(.system(size: 16, weight: .semibold)).lineLimit(1).truncationMode(.middle).help(item.name)
                Spacer()
                switch item.state {
                case .done: IconButton("folder", "Show in Finder") { m.reveal(item) }
                case .paused, .failed: IconButton("play.fill", "Resume") { m.resume(item) }
                default: IconButton("pause.fill", "Pause") { m.pause(item) }
                }
                if !item.files.isEmpty { IconButton(open ? "chevron.up" : "chevron.down", open ? "Hide files" : "Show files", action: toggle) }
                IconButton("xmark", "Remove") { m.removing = item }
            }
            GeometryReader { g in
                Rectangle().fill(item.state == .done ? Color.mint : ([.paused, .failed].contains(item.state) || m.lock == .dropped) ? .dim : .coral).frame(width: g.size.width * part)
            }
            .frame(height: 16).background(Color.tan).clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(Color.line, lineWidth: 3) }
            .accessibilityElement().accessibilityLabel("Progress").accessibilityValue("\(Int(part * 100)) percent")
            HStack(spacing: 18) {
                Text(status.first ?? "").bold().foregroundStyle(item.state == .failed ? Color.redText : .ink)
                ForEach(status.dropFirst(), id: \.self) { Text($0).foregroundStyle(Color.dim) }
            }.font(.system(size: 13)).monospacedDigit()
            if open {
                Rectangle().fill(Color.line).frame(height: 3)
                LazyVStack(spacing: 8) {
                    ForEach(item.files, id: \.index) { f in
                        HStack { Text(f.name).lineLimit(1).truncationMode(.middle); Spacer(); Text(size(f.size)).foregroundStyle(Color.dim) }
                    }
                }
            }
        }.padding(14).boxed(.raised, radius: 8)
    }
    var status: [String] {
        let amount = item.total > 0 ? ["\(size(item.completed)) of \(size(item.total))"] : []
        switch item.state {
        case .blocked where m.lock == .dropped: return ["Stopped by VPN lock"] + amount
        case .finding, .blocked: return ["Finding peers"] + amount + ["This can take a few minutes"]
        case .downloading:
            var out = ["\(Int(part * 100))%"] + amount + [speed(item.rate)]
            if item.rate > 0 {
                let f = DateComponentsFormatter(); f.unitsStyle = .short; f.maximumUnitCount = 2; f.allowedUnits = [.day, .hour, .minute, .second]
                if let t = f.string(from: Double(item.total - item.completed) / Double(item.rate)) { out.append(t + " left") }
            }
            return out + [item.peers == 1 ? "1 peer" : "\(item.peers) peers"]
        case .paused: return ["Paused"] + amount
        case .checking: return ["Checking"] + amount
        case .done: return ["Finished", size(item.total), "Every piece verified", "Not uploading"]
        case .failed: return ["Stopped: \(item.error ?? "unknown problem")"]
        @unknown default: return []
        }
    }
}

struct Check: View {
    let text: String, warn: Bool
    init(_ text: String, warn: Bool = false) { self.text = text; self.warn = warn }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: warn ? "exclamationmark" : "checkmark").font(.system(size: 9, weight: .black)).foregroundStyle(Color.onBright)
                .frame(width: 17, height: 17).background(warn ? Color.coral : .mint).overlay { Rectangle().strokeBorder(Color.line, lineWidth: 2) }.accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct Review: View {
    @EnvironmentObject var m: Model
    let review: PBReview
    private let safe: IndexSet
    @State private var wanted: IndexSet
    init(review: PBReview) {
        self.review = review
        safe = IndexSet(review.files.filter { !$0.risky }.map(\.index))
        _wanted = State(initialValue: safe)
    }
    var total: Int64 { review.files.filter { wanted.contains($0.index) }.reduce(0) { $0 + $1.size } }
    var body: some View {
        let risky = review.files.filter(\.risky).count
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(review.name).font(.system(size: 23, weight: .bold)).tracking(-0.6).lineLimit(2)
                Spacer()
                // "Tick all" still leaves out files that can run code.
                if review.files.count > 1 { Button(wanted.isEmpty ? "Tick all" : "Untick all") { wanted = wanted.isEmpty ? safe : [] }.buttonStyle(Chunky()) }
            }
            VStack(alignment: .leading, spacing: 7) {
                if review.trackers > 0 { Check("Uses \(review.trackers) tracker \(review.trackers == 1 ? "server" : "servers"), which can log your \(m.lock == .on ? "VPN\u{2019}s " : "")IP address", warn: m.lock != .on) }
                Check("File names and folders are safe")
                if risky > 0 { Check("\(risky) \(risky == 1 ? "file" : "files") can run code on your Mac. Left out unless you tick \(risky == 1 ? "it" : "them").", warn: true) }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(review.files, id: \.index) { f in
                        HStack {
                            Toggle(isOn: Binding { wanted.contains(f.index) } set: { if $0 { wanted.insert(f.index) } else { wanted.remove(f.index) } }) {
                                VStack(alignment: .leading) {
                                    Text(f.name).lineLimit(1).truncationMode(.middle).help(f.name)
                                    if f.risky { Text("Can run code").fontWeight(.semibold).foregroundStyle(Color.redText) }
                                }
                            }.toggleStyle(Tick())
                            Spacer()
                            Text(size(f.size)).foregroundStyle(Color.dim)
                        }
                    }
                }.padding(14)
            }
            .frame(height: min(260, CGFloat(review.files.count) * 32 + CGFloat(risky) * 17 + 24)).boxed(.raised, radius: 6)
            if let e = m.error { Text(e).fontWeight(.semibold).foregroundStyle(Color.redText).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 12) {
                VStack(alignment: .leading) {
                    Text(m.folder.isEmpty ? "\(size(total)). You pick the folder next." : "\(size(total)) to \((m.folder as NSString).lastPathComponent)")
                    if let f = m.freeSpace { Text("\(size(f)) free").foregroundStyle(f < total ? Color.redText : .dim) }
                }.foregroundStyle(Color.dim).font(.system(size: 13))
                Spacer()
                Button("Cancel") { m.discard(review) }.buttonStyle(Chunky()).keyboardShortcut(.cancelAction)
                Button("Download") { m.start(review, wanted) }.buttonStyle(Chunky(main: true)).keyboardShortcut(.defaultAction)
                    .disabled(total == 0 || (m.freeSpace ?? .max) < total)
            }
        }
    }
}

struct Remove: View {
    @EnvironmentObject var m: Model
    let item: PBItem
    var hasFiles: Bool { !item.path.isEmpty && FileManager.default.fileExists(atPath: item.path) }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Remove “\(item.name)”?").font(.system(size: 23, weight: .bold)).tracking(-0.6).lineLimit(3)
            if hasFiles { Text("Keeping the files only takes it off this list.") }
            HStack(spacing: 12) {
                Spacer()
                Button("Cancel") { m.removing = nil }.buttonStyle(Chunky()).keyboardShortcut(.cancelAction)
                if hasFiles { Button("Move files to Trash") { m.remove(item, trash: true) }.buttonStyle(Chunky()) }
                Button(hasFiles ? "Keep files" : "Remove") { m.remove(item, trash: false) }.buttonStyle(Chunky(main: true)).keyboardShortcut(.defaultAction)
            }
        }
    }
}

struct Settings: View {
    @EnvironmentObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button("Back to downloads") { m.settings = false }.buttonStyle(Chunky()).keyboardShortcut(.cancelAction)
            title("General")
            row("Appearance", "Auto follows your Mac") {
                HStack(spacing: -3) {
                    ForEach(["Auto", "Day", "Night"], id: \.self) { l in
                        Button(l) { m.look = l }.buttonStyle(Chunky(fill: m.look == l ? .coral : .tan, text: m.look == l ? .onBright : .ink)).accessibilityAddTraits(m.look == l ? .isSelected : [])
                    }
                }
            }
            row("Save to", m.folder.isEmpty ? "You pick a folder at your first download" : (m.folder as NSString).abbreviatingWithTildeInPath) { Button(m.folder.isEmpty ? "Choose" : "Change") { m.chooseFolder() }.buttonStyle(Chunky()) }
            row("Tell me when a download finishes", "Shows a Mac notification without the file name") { Toggle("", isOn: $m.notify).toggleStyle(Tick()).accessibilityLabel("Tell me when a download finishes") }
            title("Speed")
            row("Download limit", "MB/s, 0 means no limit") { number("Download limit", $m.down) }
            row("Upload limit", "KB/s while downloading. Uploading ends when the file is done.") { number("Upload limit", Binding { Double(m.up) } set: { m.up = max(1, Int($0)) }) }
            title("Privacy")
            row("VPN lock", "Torrent traffic uses only this connection and stops if it drops") {
                Menu {
                    Button("Off") { m.vpn = "" }
                    ForEach(m.vpns, id: \.self) { v in Button("\(v.name) (\(v.address))") { m.vpn = v.name } }
                    if m.vpns.isEmpty { Text("Connect your VPN to see it here") }
                } label: {
                    Text((m.vpn.isEmpty ? "Off" : m.vpn) + "  ▾").font(.system(size: 14, weight: .medium)).padding(.horizontal, 13).frame(minWidth: 90, minHeight: 36).boxed(.field)
                }.menuStyle(.button).buttonStyle(.plain).fixedSize().accessibilityLabel("VPN lock")
            }
            title("Always on")
            VStack(alignment: .leading, spacing: 8) {
                Check("No analytics, accounts, ads or crash reports")
                Check("Trackers are the only servers a torrent can make Pullbox contact")
                Check("Only encrypted peer connections")
                Check("Runs in the macOS sandbox, so it can reach only the folder you choose")
                Check("Downloads are marked for a macOS safety check before they open")
            }.padding(.top, 8)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    func title(_ t: String) -> some View { Text(t).font(.system(size: 20, weight: .bold)).tracking(-0.4).padding(.top, 26).padding(.bottom, 4).accessibilityAddTraits(.isHeader) }
    func row(_ name: String, _ note: String, @ViewBuilder _ control: () -> some View) -> some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) { Text(name); Text(note).font(.system(size: 13)).foregroundStyle(Color.dim) }
                Spacer()
                control()
            }.padding(.vertical, 12).padding(.trailing, 6)
            Rectangle().fill(Color.tan).frame(height: 2)
        }
    }
    func number(_ label: String, _ value: Binding<Double>) -> some View {
        TextField(label, value: value, format: .number).textFieldStyle(.plain).font(.system(size: 15, weight: .medium)).multilineTextAlignment(.trailing).padding(.horizontal, 12).frame(width: 100, height: 38).boxed(.field, shadow: 4).labelsHidden()
    }
}
