import AppKit
import Foundation

struct ClipboardPasteboardSnapshot {
    static let defaultMaxBytesPerType = 4 * 1024 * 1024
    static let defaultMaxTotalBytes = 12 * 1024 * 1024

    private static let skippedExactTypes: Set<String> = [
        "com.apple.NSFilePromiseItemMetaData",
        "NSFilesPromisePboardType",
        "Apple files promise pasteboard type",
        "com.apple.NSFilePromiseReceiver"
    ]

    private static let skippedTypePrefixes: [String] = [
        "com.apple.pasteboard.promised-"
    ]

    private static let priorityTypes: [NSPasteboard.PasteboardType] = [
        .string,
        .html,
        .rtf,
        .rtfd,
        .URL,
        .fileURL,
        .png
    ]

    private enum Value {
        case data(Data)
        case propertyList(Any)
    }

    private struct Item {
        let values: [(type: NSPasteboard.PasteboardType, value: Value)]
    }

    let changeCount: Int
    let totalBytes: Int
    let wasTruncated: Bool
    let skippedTypeCount: Int
    private let items: [Item]

    var itemCount: Int {
        items.count
    }

    init(from pasteboard: NSPasteboard) {
        self.init(
            from: pasteboard,
            maxBytesPerType: Self.defaultMaxBytesPerType,
            maxTotalBytes: Self.defaultMaxTotalBytes
        )
    }

    init(
        from pasteboard: NSPasteboard,
        maxBytesPerType: Int,
        maxTotalBytes: Int
    ) {
        changeCount = pasteboard.changeCount
        let effectiveMaxPerType = max(0, maxBytesPerType)
        let effectiveMaxTotal = max(0, maxTotalBytes)

        var capturedItems: [Item] = []
        var runningTotalBytes = 0
        var truncated = false
        var skippedCount = 0

        for item in pasteboard.pasteboardItems ?? [] {
            let rawTypes = item.types
            let itemTypeSet = Set(rawTypes)
            let orderedTypes = Self.prioritizedTypes(rawTypes)
            var values: [(type: NSPasteboard.PasteboardType, value: Value)] = []
            values.reserveCapacity(orderedTypes.count)

            for type in orderedTypes {
                if Self.shouldSkipType(type, itemTypes: itemTypeSet) {
                    skippedCount += 1
                    truncated = true
                    continue
                }

                if runningTotalBytes >= effectiveMaxTotal {
                    skippedCount += 1
                    truncated = true
                    continue
                }

                if let data = item.data(forType: type) {
                    if data.count > effectiveMaxPerType || runningTotalBytes + data.count > effectiveMaxTotal {
                        skippedCount += 1
                        truncated = true
                        continue
                    }
                    values.append((type, .data(data)))
                    runningTotalBytes += data.count
                    continue
                }

                if let propertyList = item.propertyList(forType: type) {
                    let estimatedBytes = Self.estimatedPropertyListBytes(propertyList)
                    if estimatedBytes > effectiveMaxPerType || runningTotalBytes + estimatedBytes > effectiveMaxTotal {
                        skippedCount += 1
                        truncated = true
                        continue
                    }
                    values.append((type, .propertyList(propertyList)))
                    runningTotalBytes += estimatedBytes
                }
            }

            if !values.isEmpty {
                capturedItems.append(Item(values: values))
            }
        }

        items = capturedItems
        totalBytes = runningTotalBytes
        wasTruncated = truncated
        skippedTypeCount = skippedCount
    }

    static func shouldSkipType(
        _ type: NSPasteboard.PasteboardType,
        itemTypes: Set<NSPasteboard.PasteboardType>
    ) -> Bool {
        let raw = type.rawValue
        if skippedExactTypes.contains(raw) {
            return true
        }
        for prefix in skippedTypePrefixes where raw.hasPrefix(prefix) {
            return true
        }
        if itemTypes.contains(.png),
           type == .tiff || raw == "NeXT TIFF v4.0 pasteboard type" {
            return true
        }
        return false
    }

    private static func prioritizedTypes(_ types: [NSPasteboard.PasteboardType]) -> [NSPasteboard.PasteboardType] {
        guard types.count > 1 else { return types }
        let present = Set(types)
        var ordered: [NSPasteboard.PasteboardType] = []
        ordered.reserveCapacity(types.count)
        var seen: Set<NSPasteboard.PasteboardType> = []

        for preferred in priorityTypes where present.contains(preferred) {
            ordered.append(preferred)
            seen.insert(preferred)
        }
        for type in types where !seen.contains(type) {
            ordered.append(type)
            seen.insert(type)
        }
        return ordered
    }

    private static func estimatedPropertyListBytes(_ propertyList: Any) -> Int {
        switch propertyList {
        case let data as Data:
            return data.count
        case let string as String:
            return string.utf8.count
        case let array as [Any]:
            return array.reduce(0) { $0 + estimatedPropertyListBytes($1) }
        case let dict as [AnyHashable: Any]:
            return dict.reduce(0) { partial, entry in
                partial + estimatedPropertyListBytes(entry.key) + estimatedPropertyListBytes(entry.value)
            }
        default:
            return 64
        }
    }

    @discardableResult
    func restore(to pasteboard: NSPasteboard) -> Bool {
        _ = pasteboard.clearContents()
        guard !items.isEmpty else { return true }

        let restoredItems = items.map { snapshotItem in
            let item = NSPasteboardItem()
            for value in snapshotItem.values {
                switch value.value {
                case .data(let data):
                    item.setData(data, forType: value.type)
                case .propertyList(let propertyList):
                    item.setPropertyList(propertyList, forType: value.type)
                }
            }
            return item
        }
        return pasteboard.writeObjects(restoredItems)
    }

    @discardableResult
    func restore(
        to pasteboard: NSPasteboard,
        ifChangeCountIs expectedChangeCount: Int,
        andStringIs expectedString: String?
    ) -> Bool {
        guard pasteboard.changeCount == expectedChangeCount,
              pasteboard.string(forType: .string) == expectedString else {
            return false
        }
        return restore(to: pasteboard)
    }
}

struct ClipboardTransaction {
    static let markerType = NSPasteboard.PasteboardType("local.douvo.clipboard-transaction")

    let id: UUID
    let insertedText: String
    let insertedChangeCount: Int
    private let original: ClipboardPasteboardSnapshot

    var originalSnapshot: ClipboardPasteboardSnapshot {
        original
    }

    var originalChangeCount: Int {
        original.changeCount
    }

    var originalWasTruncated: Bool {
        original.wasTruncated
    }

    var originalTotalBytes: Int {
        original.totalBytes
    }

    static func begin(
        text: String,
        in pasteboard: NSPasteboard = .general,
        source: String = Bundle.main.bundleIdentifier ?? "local.douvo.voice",
        preservingOriginal: ClipboardPasteboardSnapshot? = nil
    ) -> ClipboardTransaction? {
        let original = preservingOriginal ?? ClipboardPasteboardSnapshot(from: pasteboard)
        let id = UUID()

        _ = pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setString(id.uuidString, forType: markerType)
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
        item.setString(source, forType: NSPasteboard.PasteboardType("org.nspasteboard.source"))

        guard pasteboard.writeObjects([item]) else {
            _ = original.restore(to: pasteboard)
            return nil
        }

        return ClipboardTransaction(
            id: id,
            insertedText: text,
            insertedChangeCount: pasteboard.changeCount,
            original: original
        )
    }

    func matchesCurrentPasteboard(_ pasteboard: NSPasteboard = .general) -> Bool {
        guard pasteboard.changeCount == insertedChangeCount else { return false }
        guard pasteboard.string(forType: .string) == insertedText else { return false }
        guard pasteboard.pasteboardItems?.count == 1,
              pasteboard.pasteboardItems?.first?.string(forType: Self.markerType) == id.uuidString else {
            return false
        }
        return true
    }

    @discardableResult
    func restoreIfUnchanged(in pasteboard: NSPasteboard = .general) -> Bool {
        guard matchesCurrentPasteboard(pasteboard) else { return false }
        return original.restore(to: pasteboard)
    }
}
