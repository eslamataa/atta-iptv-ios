import SwiftUI
import UniformTypeIdentifiers

struct WatchCenter:View {
    @EnvironmentObject var app:Session
    var body:some View { PersonalVideos(queue:app.saves) }
}

private struct PersonalVideos:View {
    @EnvironmentObject var app:Session
    @ObservedObject var queue:SaveQueue
    @State private var items = [SavedMedia]()
    @State private var picking = false
    @State private var pending:SavedMedia?
    @State private var photo:SavedMedia?
    @State private var tab = 0
    @State private var loadKey = UUID()
    @State private var importing = false
    @State private var importTask:Task<Void,Never>?
    private var rows:[SavedMedia] {
        items.filter { row in
            switch tab {
            case 1:row.kind == "saved" || row.kind == "import"
            case 2:row.kind == "video" || row.kind == "clip"
            case 3:row.kind == "audio"
            case 4:row.kind == "image"
            default:true
            }
        }
    }
    private func open(_ media:SavedMedia) {
        if media.kind == "image" { photo = media;return }
        let scope = app.extraScope
        guard let entry = try? media.channel(scope) else { app.notice = "destination";return }
        let batch = rows.filter { $0.kind != "image" }.compactMap { try? $0.channel(scope) }
        app.openTitle(entry,within:batch)
    }
    private func importFiles(_ urls:[URL]) {
        let scope = app.extraScope
        guard !importing,urls.count <= 50 else { app.notice = "destination";return }
        importing = true
        importTask = Task {
            defer { importing = false;loadKey = UUID() }
            for url in urls {
                guard !Task.isCancelled,app.extraScope == scope else { return }
                do { _ = try await MediaShelf.shared.importFile(url,scope) }
                catch { if !Task.isCancelled { app.notice = "destination" } }
            }
        }
    }
    @ViewBuilder private var actions:some View {
        HStack {
            Button { picking = true } label:{ Label(app.t("Import my videos or audio","استيراد فيديو أو صوت"),systemImage:"folder.badge.plus") }
                .buttonStyle(BlueButton()).disabled(importing)
            if importing {
                ProgressView()
                Button(app.t("Stop","إيقاف")) { importTask?.cancel() }
            }
            let available = app.library.scope.filter(AssetRights.download)
            if !available.isEmpty {
                Button { queue.add(available,app:app) } label:{
                    Label(app.t("Save ATTA previews","حفظ معاينات ATTA"),systemImage:"arrow.down.circle")
                }.buttonStyle(BlueButton(plain:true)).disabled(queue.running)
            }
        }
        if queue.total > 0 {
            HStack {
                VStack(alignment:.leading,spacing:6) {
                    Text(verbatim:queue.running ? queue.current:app.t("Queue finished","انتهت القائمة")).font(.headline)
                    ProgressView(value:Double(queue.count),total:Double(max(1,queue.total))).tint(Color.ice)
                }
                Text(verbatim:TimeLabel.isolated("\(queue.count-queue.failures) / \(queue.total)")).monospacedDigit()
                if queue.failures > 0 { Text(app.t("Failed ","تعذّر ")+String(queue.failures)).foregroundStyle(.orange) }
                Button { queue.cancel() } label:{ Image(systemName:"xmark.circle").frame(width:44,height:44) }
                    .accessibilityLabel(app.t("Stop queue","إيقاف القائمة"))
            }.panel()
        }
    }
    private func card(_ row:SavedMedia) -> some View {
        HStack(spacing:10) {
            Button { open(row) } label:{
                HStack(spacing:12) {
                    SavedThumb(row:row)
                    VStack(alignment:.leading,spacing:7) {
                        Text(verbatim:row.label).font(.headline).lineLimit(2)
                        Text(verbatim:row.ext.uppercased()+" · "+ByteCountFormatter.string(fromByteCount:row.bytes,countStyle:.file)+" · "+row.created.formatted(date:.abbreviated,time:.shortened))
                            .font(.caption).foregroundStyle(Color.quiet)
                        if let duration = row.duration { Text(TimeLabel.isolated(TimeLabel.clock(duration))).font(.caption.bold().monospacedDigit()).foregroundStyle(Color.ice) }
                    }
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).multilineTextAlignment(.leading)
            if let file = try? row.url(app.extraScope) {
                ShareLink(item:file,preview:SharePreview(row.label)) { Image(systemName:"square.and.arrow.up").frame(width:44,height:44) }
                    .accessibilityLabel(app.t("Save or share","حفظ أو مشاركة"))
            }
            Button(role:.destructive) { pending = row } label:{ Image(systemName:"trash").frame(width:44,height:44) }
                .accessibilityLabel(app.t("Delete","حذف"))
        }.padding(12).background(Color.surface,in:.rect(cornerRadius:15))
    }
    var body:some View {
        LazyVStack(alignment:.leading,spacing:15) {
            actions
            Text(app.t("Import files you own. Saving and editing are available for your files and ATTA samples. Provider streams remain playback-only unless authorized by the source.",
                       "استورد ملفاتك الشخصية. الحفظ والقص متاحان لملفاتك ومعاينات ATTA. بث المزوّد للمشاهدة فقط ما لم يُصرّح المصدر بالحفظ."))
                .font(.footnote).foregroundStyle(Color.quiet)
            Picker(app.t("Media type","نوع الملف"),selection:$tab) {
                Text(app.t("All","الكل")).tag(0);Text(app.t("Offline","المحفوظ")).tag(1)
                Text(app.t("Clips","مقاطع")).tag(2);Text(app.t("Audio","صوت")).tag(3);Text(app.t("Photos","صور")).tag(4)
            }.pickerStyle(.segmented)
            if rows.isEmpty { ContentUnavailableView(app.t("No items yet","مفيش ملفات لسه"),systemImage:"film.stack") }
            ForEach(rows) { row in card(row) }
        }
        .fileImporter(isPresented:$picking,allowedContentTypes:[.movie,.audio],allowsMultipleSelection:true) { result in
            if case .success(let urls) = result { importFiles(urls) }
        }
        .task(id:loadKey.uuidString+"-"+String(queue.changes)) {
            do { items = try await MediaShelf.shared.entries(app.extraScope) } catch { app.show(error) }
        }
        .onDisappear { if photo == nil { importTask?.cancel() } }
        .confirmationDialog(app.t("Delete this device copy?","حذف النسخة الموجودة على الجهاز؟"),isPresented:Binding(get:{pending != nil},set:{if !$0 { pending = nil }}),titleVisibility:.visible,presenting:pending) { row in
            Button(app.t("Delete","حذف"),role:.destructive) {
                Task { await app.perform { try await MediaShelf.shared.remove(row,app.extraScope); loadKey = UUID() } }
            }
        }
        .fullScreenCover(item:$photo) { media in
            ZStack(alignment:.topTrailing) {
                Color.black.ignoresSafeArea()
                if let file = try? media.url(app.extraScope),let image = UIImage(contentsOfFile:file.path) {
                    Image(uiImage:image).resizable().scaledToFit().frame(maxWidth:.infinity,maxHeight:.infinity)
                }
                Button { photo = nil } label:{ Image(systemName:"xmark").foregroundStyle(.white).frame(width:48,height:48).background(.ultraThinMaterial,in:.circle) }
                    .accessibilityLabel(app.t("Close","إغلاق")).padding(10)
            }
        }
    }
}

struct SavedThumb:View {
    @EnvironmentObject var app:Session
    let row:SavedMedia
    @State private var frame:UIImage?
    var body:some View {
        Color.brand.opacity(0.15).frame(width:118,height:70).overlay {
            if let frame { Image(uiImage:frame).resizable().scaledToFill() }
            else { Image(systemName:row.icon).foregroundStyle(Color.ice).font(.title) }
        }.clipShape(.rect(cornerRadius:10)).accessibilityHidden(true).task(id:row.id) {
            frame = nil
            if let data = try? await MediaShelf.shared.thumbnail(row,scope:app.extraScope),!Task.isCancelled {
                frame = UIImage(data:data)
            }
        }
    }
}
