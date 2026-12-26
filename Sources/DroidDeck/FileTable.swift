import SwiftUI
import UniformTypeIdentifiers

enum FileAction {
    case open, preview, download, rename, delete, copy, cut, paste, copyPath, newFolder, up, refresh
}

struct FileTable: NSViewRepresentable {
    let entries: [Entry]
    @Binding var selection: Set<String>
    let isPrivate: Bool
    let busy: Bool
    let canPaste: Bool
    let action: (FileAction, [Entry]) -> Void
    let drop: ([URL],Entry?) -> Void
    let promise: (Entry, URL, @escaping (Error?) -> Void) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.drawsBackground = false
        let table = FileList(frame: scroll.contentView.bounds)
        table.style = .inset
        table.backgroundColor = .clear
        table.rowHeight = 34
        table.intercellSpacing = NSSize(width: 12, height: 2)
        table.autoresizingMask = [.width]
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.allowsColumnReordering = false
        table.allowsMultipleSelection = true
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask([], forLocal: true)
        func add(_ key: String, _ title: String, width: CGFloat, minimum: CGFloat) {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key))
            column.title = title
            column.minWidth = minimum
            column.width = width
            column.isEditable = false
            column.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: key == "name")
            if key == "size" { column.headerCell.alignment = .right }
            table.addTableColumn(column)
        }
        add("name", "名称", width: 150, minimum: 135)
        add("size", "大小", width: 104, minimum: 72)
        add("date", "修改时间", width: 164, minimum: 105)
        table.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.target = table
        table.doubleAction = #selector(FileList.openRow)
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        let source = context.coordinator
        let reload = entries != source.model.entries || entries.count != source.rows.count
        source.model = self
        source.sync(table, reload: reload)
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
        var model: FileTable
        private(set) var rows: [Entry] = []
        private var syncing = false
        init(_ model: FileTable) { self.model = model }

        func sync(_ table: NSTableView, reload: Bool) {
            syncing = true
            defer { syncing = false }
            if reload {
                let order = table.sortDescriptors.first
                let key = order?.key
                let ascending = order?.ascending ?? true
                rows = model.entries.sorted { a, b in
                    if a.folder != b.folder { return a.folder }
                    if key == "size", !a.folder, a.size != b.size { return ascending ? a.size < b.size : a.size > b.size }
                    if key == "date", a.date != b.date {
                        let left = a.date ?? .distantPast, right = b.date ?? .distantPast
                        return ascending ? left < right : left > right
                    }
                    return a.id.localizedStandardCompare(b.id) == (key == "name" && !ascending ? .orderedDescending : .orderedAscending)
                }
                table.reloadData()
            }
            let selected = model.selection
            if !reload && selected == Set(items(table).map(\.id)) { return }
            let indexes = IndexSet(rows.indices.filter { selected.contains(rows[$0].id) })
            table.selectRowIndexes(indexes, byExtendingSelection: false)
            if let first = indexes.first { table.scrollRowToVisible(first) }
        }

        func items(_ table: NSTableView) -> [Entry] {
            table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0] : nil }
        }
        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !syncing, let table = notification.object as? NSTableView else { return }
            model.selection = Set(items(table).map(\.id))
        }
        func tableView(_ table: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            sync(table, reload: true)
        }
        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
        func tableView(_ table: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            tableColumn?.identifier.rawValue == "name" ? rows[row].id : nil
        }
        func tableView(_ table: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let key = tableColumn?.identifier else { return nil }
            let cell = table.makeView(withIdentifier: key, owner: nil) as? FileCell ?? FileCell(key)
            cell.show(rows[row])
            return cell
        }

        func tableView(_ table: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                       proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
            guard !model.isPrivate, !model.busy, model.canPaste, info.draggingSource == nil,
                  info.draggingPasteboard.canReadObject(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true])
            else { return [] }
            let intoFolder = operation == .on && rows.indices.contains(row) && rows[row].folder
            table.setDropRow(intoFolder ? row : -1, dropOperation:.on)
            return .copy
        }

        func tableView(_ table: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                       dropOperation operation: NSTableView.DropOperation) -> Bool {
            guard model.canPaste, !model.busy, !model.isPrivate, info.draggingSource == nil,
                  let files = info.draggingPasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL],
                  !files.isEmpty else { return false }
            let folder = operation == .on && rows.indices.contains(row) && rows[row].folder ? rows[row] : nil
            model.drop(files,folder)
            return true
        }

        func tableView(_ table: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            let entry = rows[row]
            guard !model.busy, !model.isPrivate, !entry.link else { return nil }
            let writer = FileWriter(entry, write: model.promise)
            var type: UTType = entry.folder ? .folder : .data
            if !entry.folder, let inferred = UTType(filenameExtension: (entry.id as NSString).pathExtension),
               inferred.conforms(to: .data) { type = inferred }
            let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: writer)
            // The delegate is weak. Keep the original entry and destination callback
            // alive even when the user leaves the source folder during a drag.
            provider.userInfo = writer
            return provider
        }
    }
}

private final class FileList: NSTableView {
    private var source: FileTable.Coordinator? { dataSource as? FileTable.Coordinator }
    private var items: [Entry] { source?.items(self) ?? [] }

    private func enabled(_ action: FileAction, _ files: [Entry]) -> Bool {
        guard let model = source?.model else { return false }
        if action == .copyPath { return !files.isEmpty }
        if model.busy { return false }
        let usable = !files.isEmpty && !files.contains(where: \.link)
        switch action {
        case .refresh, .up: return true
        case .paste: return !model.isPrivate && model.canPaste
        case .newFolder: return !model.isPrivate
        case .open: return usable && files.count == 1
        case .preview: return usable && files.count == 1 && !files[0].folder
        case .download: return usable && (!model.isPrivate || files.count == 1)
        case .rename: return usable && !model.isPrivate && files.count == 1
        default: return usable && !model.isPrivate
        }
    }

    private func perform(_ action: FileAction) {
        let files = items
        if enabled(action, files) { source?.model.action(action, files) }
    }
    @objc func openRow() {
        guard clickedRow >= 0 else { return }
        selectRowIndexes(IndexSet(integer: clickedRow), byExtendingSelection: false)
        perform(.open)
    }
    @objc private func choose(_ sender: NSMenuItem) {
        if let action = sender.representedObject as? FileAction { perform(action) }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        if row < 0 { deselectAll(nil) }
        else if !isRowSelected(row) { selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        window?.makeFirstResponder(self)
        let files = items, isPrivate = source?.model.isPrivate == true
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ action: FileAction, _ title: String, _ icon: String) {
            let item = menu.addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action
            item.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
            item.isEnabled = enabled(action, files)
        }
        if !files.isEmpty {
            if files.count == 1 {
                if files[0].folder { add(.open, "打开", "folder") }
                else { add(.preview, "快速查看", "eye") }
            }
            add(.download, isPrivate && files.first?.folder == true ? "导出为 TAR…" : "下载到 Mac…", "arrow.down.to.line")
            add(.copyPath, "复制路径", "link")
            menu.addItem(.separator())
            if !isPrivate {
                add(.copy, "复制", "doc.on.doc")
                add(.cut, "剪切", "scissors")
                if files.count == 1 { add(.rename, "重命名…", "pencil") }
                add(.delete, "删除…", "trash")
                menu.addItem(.separator())
            }
        }
        if !isPrivate {
            add(.paste, "粘贴到当前目录", "doc.on.clipboard")
            add(.newFolder, "新建文件夹…", "folder.badge.plus")
        }
        add(.refresh, "刷新", "arrow.clockwise")
        return menu
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self && event.modifierFlags.intersection([.command,.option,.control,.shift]) == .command {
            switch event.keyCode {
            case 125: perform(.open); return true
            case 126: perform(.up); return true
            case 51, 117: perform(.delete); return true
            default: break
            }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": selectAll(nil)
            case "c": perform(.copy)
            case "x": perform(.cut)
            case "v": perform(.paste)
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty {
            switch event.keyCode {
            case 36, 76: perform(items.first?.folder == true ? .open : .rename); return
            case 49: perform(.preview); return
            default: break
            }
        }
        super.keyDown(with: event)
    }
}

private final class FileWriter: NSObject, NSFilePromiseProviderDelegate {
    private let entry: Entry
    private let write: (Entry, URL, @escaping (Error?) -> Void) -> Void
    init(_ entry: Entry, write: @escaping (Entry, URL, @escaping (Error?) -> Void) -> Void) {
        self.entry = entry
        self.write = write
    }
    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { entry.id }
    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void) {
        Task { @MainActor in write(entry, url, completionHandler) }
    }
}

private final class FileCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private var tint: NSColor = .secondaryLabelColor
    private var isName: Bool { identifier?.rawValue == "name" }

    init(_ column: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        identifier = column
        textField = label
        label.font = .systemFont(ofSize: isName ? 13 : 12)
        label.lineBreakMode = isName ? .byTruncatingMiddle : .byTruncatingTail
        label.alignment = column.rawValue == "size" ? .right : .left
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: isName ? 30 : 0),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        if isName {
            let icon = NSImageView()
            addSubview(icon)
            imageView = icon
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.symbolConfiguration = .init(pointSize: 16, weight: .regular)
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                icon.widthAnchor.constraint(equalToConstant: 20),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
        }
    }
    required init?(coder: NSCoder) { nil }

    override var backgroundStyle: NSView.BackgroundStyle { didSet { colors() } }
    private func colors() {
        let active = backgroundStyle == .emphasized
        label.textColor = active ? .alternateSelectedControlTextColor : (isName ? .labelColor : .secondaryLabelColor)
        imageView?.contentTintColor = active ? .alternateSelectedControlTextColor : tint
    }
    func show(_ entry: Entry) {
        switch identifier?.rawValue {
        case "name":
            label.stringValue = entry.id
            toolTip = entry.id
            let (icon, color) = symbol(entry)
            imageView?.image = NSImage(systemSymbolName: icon, accessibilityDescription: entry.folder ? "文件夹" : nil)
            tint = color
        case "size": label.stringValue = entry.folder || entry.link ? "—" : (entry.size == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
        default: label.stringValue = entry.date?.formatted(date: .numeric, time: .shortened) ?? "—"
        }
        colors()
    }
    private func symbol(_ entry: Entry) -> (String, NSColor) {
        if entry.link { return ("link", .secondaryLabelColor) }
        if entry.folder { return ("folder.fill", .systemBlue) }
        switch (entry.id as NSString).pathExtension.lowercased() {
        case "jpg","jpeg","png","heic","gif","webp","bmp","avif": return ("photo.fill", .systemTeal)
        case "mov","mkv","mp4","webm","avi","3gp": return ("film.fill", .systemPurple)
        case "mp3","flac","wav","aac","m4a","opus","ogg": return ("music.note", .systemPink)
        case "apk","aab","apks","xapk": return ("shippingbox.fill", .systemGreen)
        case "zip","tar","gz","rar","7z","bz2","xz": return ("doc.zipper", .systemOrange)
        case "pdf": return ("doc.richtext", .systemRed)
        case "xml","json","yaml","html","log","txt","md": return ("doc.text", .systemIndigo)
        default: return ("doc", .secondaryLabelColor)
        }
    }
}
