import Testing
import OpenPathCore

@Suite("保存ファイル名欄の探索")
struct SaveFilenameSearchTests {
    private func locate(
        _ root: FakeAXElement,
        cutoff: ScanCutoff = .never,
        children: (FakeAXElement) -> [FakeAXElement] = { $0.children }
    ) throws -> FakeAXElement? {
        try SaveFilenameSearch.locate(
            in: root, cutoff: cutoff, role: { $0.role }, subrole: { $0.subrole },
            title: { $0.title }, description: { $0.placeholder }, identifier: { $0.identifier }, children: children
        )
    }

    private var filename: FakeAXElement { .textField("filename", placeholder: "Save As:") }
    private var save: FakeAXElement { FakeAXElement(name: "save", role: "AXButton", title: "Save") }

    @Test func findsFilenameInRemoteSheetAndSkipsGoToSheet() throws {
        let root = FakeAXElement.standardWindow([
            .textField("host-name", placeholder: "名前:"),
            .sheet("remote", [.group("view", [filename, save]), .goToSheetWindow()]),
        ])
        #expect(try locate(root)?.name == "filename")
    }

    @Test("ホストのウィンドウの要素が多くても、ホストの中へは降りずにシートの名前欄を見つける")
    func findsFilenameBehindCrowdedHostWindow() throws {
        let root = FakeAXElement.standardWindow([
            .crowdedTabStrip(),
            .sheet("save-sheet", [.group("view", [filename, save])]),
        ])
        var expanded: [String] = []
        let field = try locate(root) { node in
            expanded.append(node.name)
            return node.children
        }
        #expect(field?.name == "filename")
        #expect(!expanded.contains("tab-strip"))
    }

    /// 名前欄と保存ボタンを、group を count 段重ねた奥に置く。
    private func nested(_ count: Int) -> [FakeAXElement] {
        (0..<count).reduce([filename, save]) { children, level in [.group("group-\(level)", children)] }
    }

    @Test("ホストのウィンドウからは、入れ子のシートの中をパネル判定と同じ深さまで探す")
    func findsFilenameInDeeplyNestedRemoteSheet() throws {
        // ウィンドウ > シート > シート > group 5 段 > 名前欄（深さ 8）
        let reachable = FakeAXElement.standardWindow([.sheet("outer", [.sheet("inner", nested(5))])])
        #expect(try locate(reachable)?.name == "filename")
        let tooDeep = FakeAXElement.standardWindow([.sheet("outer", [.sheet("inner", nested(6))])])
        #expect(try locate(tooDeep) == nil)
    }

    @Test("起点がパネルなら、探す深さは既定のまま")
    func panelRootKeepsDefaultDepth() throws {
        #expect(try locate(.dialog(nested(5)))?.name == "filename")
        #expect(try locate(.dialog(nested(6))) == nil)
    }

    @Test("保存/選択ボタンの空白と改行を除いて名前欄を探す", arguments: [" Save ", "\n保存\t", " Open ", "\nChoose\n"])
    func paddedButtonTitle(title: String) throws {
        var button = save
        button.title = title
        #expect(try locate(.dialog([filename, button]))?.name == "filename")
    }

    @Test func doesNotPairSaveButtonWithAnotherSheet() throws {
        #expect(try locate(.standardWindow([.sheet("one", [filename]), .sheet("two", [save])])) == nil)
    }

    @Test func ignoresSearchAndListRenameFields() throws {
        var search = filename
        search.subrole = "AXSearchField"
        let list = FakeAXElement(name: "list", role: "AXOutline", children: [filename])
        #expect(try locate(.dialog([search, list, save])) == nil)
    }

    @Test func ambiguousNamesAreRejected() throws {
        #expect(try locate(.dialog([filename, .textField("second-name", placeholder: "名前:"), save])) == nil)
    }

    @Test func cutoffStopsBeforeReading() {
        #expect(throws: ScanCutoff.Reached.self) {
            try locate(.dialog([filename, save]), cutoff: ScanCutoff { true })
        }
    }
}
