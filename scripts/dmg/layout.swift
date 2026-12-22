// Writes the window of a disk image: its size, its background and the places of the icons. Finder keeps these in
// .DS_Store. Writing that file directly needs no Finder, so macOS asks for no permission and no window opens.
// Usage: layout <mounted volume> <Name.app>
import Foundation

let volume = URL(fileURLWithPath: CommandLine.arguments[1]), app = CommandLine.arguments[2]
let window = "{{200, 160}, {660, 432}}" // With the title bar, which takes 32 points.
let appPlace = (165, 232), applicationsPlace = (495, 232)
// People who let Finder show hidden files would see these, so they lie outside the window.
let hidden = [".background", ".VolumeIcon.icns", ".fseventsd", ".Trashes"]

struct Failure: Error { let text: String }

extension Data {
    mutating func add(_ value: some FixedWidthInteger) { Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) } }
    mutating func add(_ text: String) { append(contentsOf: text.utf8) }
    func padded(to size: Int) -> Data { self + Data(count: size - count) }
}

/// The old kind of link to a file. Finder finds the background by it. The new kind, a bookmark, would also name the
/// disk and the folders of the Mac that builds the image.
func alias(to file: URL) throws -> Data {
    let path = file.path, folder = file.deletingLastPathComponent()
    var target = stat(), parent = stat()
    guard lstat(path, &target) == 0, lstat(folder.path, &parent) == 0 else { throw Failure(text: "No \(path)") }
    let values = try volume.resourceValues(forKeys: [.volumeNameKey, .volumeCreationDateKey])
    guard let name = values.volumeName, let created = values.volumeCreationDate else { throw Failure(text: "Not a volume") }
    // Seconds since 1904, as in the days of the classic Mac.
    func seconds(_ unix: Int) -> UInt32 { UInt32(truncatingIfNeeded: unix + 2_082_844_800) }
    func short(_ text: String, _ size: Int) -> Data {
        let bytes = Data(text.utf8.prefix(size - 1))
        return (Data([UInt8(bytes.count)]) + bytes).padded(to: size)
    }
    var body = Data()
    body.add(Int16(0)) // A file.
    body.append(short(name, 28))
    body.add(seconds(Int(created.timeIntervalSince1970)))
    body.add("H+")
    body.add(Int16(5)) // A disk that can be ejected.
    body.add(UInt32(truncatingIfNeeded: parent.st_ino))
    body.append(short(file.lastPathComponent, 64))
    body.add(UInt32(truncatingIfNeeded: target.st_ino))
    body.add(seconds(target.st_birthtimespec.tv_sec))
    body.append(Data(count: 8)) // Type and creator.
    body.add(Int16(-1))
    body.add(Int16(-1))
    body.append(Data(count: 4 + 2 + 10))
    func part(_ tag: Int16, _ data: Data) {
        body.add(tag)
        body.add(UInt16(data.count))
        body.append(data)
        if data.count % 2 == 1 { body.append(0) }
    }
    func long(_ text: String) -> Data {
        var data = Data()
        data.add(UInt16(text.utf16.count))
        text.utf16.forEach { data.add($0) }
        return data
    }
    let inside = "/" + folder.lastPathComponent + "/" + file.lastPathComponent
    part(0, Data(folder.lastPathComponent.utf8))
    part(2, Data((name + inside.replacingOccurrences(of: "/", with: ":")).utf8))
    part(14, long(file.lastPathComponent))
    part(15, long(name))
    part(18, Data(inside.utf8))
    part(19, Data(volume.path.utf8))
    body.add(Int16(-1))
    body.add(UInt16(0))
    var record = Data(count: 4)
    record.add(UInt16(body.count + 8))
    record.add(UInt16(2))
    return record + body
}

struct Record {
    let file: String, code: String, value: Data
    init(_ file: String, _ code: String, blob: Data) {
        (self.file, self.code) = (file, code)
        var value = Data("blob".utf8)
        value.add(UInt32(blob.count))
        self.value = value + blob
    }
    init(_ code: String, raw: Data) { (file, self.code, value) = (".", code, raw) }
    init(_ code: String, plist: [String: Any]) throws {
        self.init(".", code, blob: try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0))
    }
    init(_ file: String, at place: (Int, Int)) {
        var data = Data()
        data.add(UInt32(place.0))
        data.add(UInt32(place.1))
        data.add(UInt64(0xffff_ffff_ffff_0000))
        self.init(file, "Iloc", blob: data)
    }
}

let background = try alias(to: volume.appending(path: ".background/background.tiff"))
var records = [
    try Record("bwsp", plist: [
        "WindowBounds": window, "ShowSidebar": false, "ContainerShowSidebar": false, "ShowToolbar": false, "ShowTabView": false,
        "ShowStatusBar": false, "ShowPathbar": false, "PreviewPaneVisibility": false, "SidebarWidth": 0,
    ]),
    try Record("icvp", plist: [
        "viewOptionsVersion": 1, "backgroundType": 2, "backgroundImageAlias": background,
        "backgroundColorRed": 208.0 / 255, "backgroundColorGreen": 1.0, "backgroundColorBlue": 0.0,
        "arrangeBy": "none", "iconSize": 128.0, "textSize": 14.0, "labelOnBottom": true, "showItemInfo": false, "showIconPreview": false,
        "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0, "scrollPositionX": 0.0, "scrollPositionY": 0.0,
    ]),
    Record("vSrn", raw: Data("long".utf8) + Data([0, 0, 0, 1])),
    Record("icvl", raw: Data("typeicnv".utf8)),
    Record(app, at: appPlace),
    Record("Applications", at: applicationsPlace),
]
for (number, name) in hidden.enumerated() { records.append(Record(name, at: (1000 + number * 160, 232))) }
records.sort { ($0.file.lowercased(), $0.code) < ($1.file.lowercased(), $1.code) }

// .DS_Store: a header, a small record about the tree, the table of blocks, and one page with all the records.
var page = Data()
page.add(UInt32(0))
page.add(UInt32(records.count))
for record in records {
    page.add(UInt32(record.file.utf16.count))
    record.file.utf16.forEach { page.add($0) }
    page.add(record.code)
    page.append(record.value)
}
guard page.count <= 4096 else { throw Failure(text: "Too much for one page: \(page.count)") }

var tree = Data()
for number in [2, 0, records.count, 1, 4096] { tree.add(UInt32(number)) }

var table = Data()
table.add(UInt32(3))
table.add(UInt32(0))
// Where each block is, with the power of two that is its size in the low bits.
for block in [2048 | 11, 32 | 5, 4096 | 12] { table.add(UInt32(block)) }
table = table.padded(to: 8 + 256 * 4)
table.add(UInt32(1))
table.append(4)
table.add("DSDB")
table.add(UInt32(1))
for power in 0..<32 { // The free blocks of each size.
    let free = (6...10).contains(power) || (13...30).contains(power)
    table.add(UInt32(free ? 1 : 0))
    if free { table.add(UInt32(1) << power) }
}

var store = Data()
store.add(UInt32(1))
store.add("Bud1")
for number in [2048, 2048, 2048] { store.add(UInt32(number)) }
store.append(contentsOf: [0, 0, 0x10, 0x0c, 0, 0, 0, 0x87, 0, 0, 0x20, 0x0b, 0, 0, 0, 0])
store = store.padded(to: 4 + 32) + tree.padded(to: 32)
store = store.padded(to: 4 + 2048) + table.padded(to: 2048) + page.padded(to: 4096)
try store.write(to: volume.appending(path: ".DS_Store"))

// Tells Finder that the volume has an icon of its own, the one in .VolumeIcon.icns.
var info = [UInt8](repeating: 0, count: 32)
info[8] = 4
guard setxattr(volume.path, "com.apple.FinderInfo", info, info.count, 0, 0) == 0 else { throw Failure(text: "No volume icon") }
