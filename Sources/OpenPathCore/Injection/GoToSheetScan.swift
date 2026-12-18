/// 移動先シートの出現判定に使う、AX ツリーの集計結果（DSN-001 §3.1 ステップ 4）。
///
/// DSN-001 の判定条件「パネルの子孫に AXSheet または placeholder にパスを示す語を含む入力欄が出現」を、
/// ⌘⇧G の送出前（基準）と後の集計の比較として扱う。送出前からあるシート（パネル自体がシートの場合）を誤認しないため。
/// macOS 13 以降の移動先シートの入力欄（placeholder が無く AXIdentifier で見分ける）も数え、
/// 基準の時点で既にあれば、移動先シートは ⌘⇧G を送る前から開いているとみなす（Issue #95）。
/// AX から切り離し、要素の型と属性の読み方を呼び出し側から受け取ることでユニットテスト可能にしている。
public struct GoToSheetScan: Equatable, Sendable {
    /// ロール名は AX の定数（kAXSheetRole 等）と同じ文字列。Core に ApplicationServices を持ち込まないため文字列で持つ。
    static let sheetRole = "AXSheet"
    /// 旧来の移動先シートは入力欄がコンボボックスのため、両方を対象にする。
    static let pathFieldRoles: Set<String> = ["AXTextField", "AXComboBox"]
    /// 比較は小文字で行う。
    static let placeholderKeywords = ["パス", "path", "go to"]
    /// 行やセルが大量にあり移動先シートを含まない要素。中へ降りないことで AX の往復を減らす。
    static let prunedRoles: Set<String> = ["AXBrowser", "AXOutline", "AXTable", "AXList", "AXWebArea"]

    public let sheetCount: Int
    /// placeholder がパスを示す入力欄の数。
    public let pathFieldCount: Int
    /// AXIdentifier が移動先シートの入力欄（`GoToFieldSearch.pathFieldIdentifier`）の入力欄の数（Issue #95）。
    public let goToFieldCount: Int

    public init(sheetCount: Int, pathFieldCount: Int, goToFieldCount: Int = 0) {
        self.sheetCount = sheetCount
        self.pathFieldCount = pathFieldCount
        self.goToFieldCount = goToFieldCount
    }

    /// 移動先シートの入力欄があるか。⌘⇧G を送る前の基準でこれが真なら、移動先シートは既に開いている（Issue #95）。
    public var hasGoToField: Bool {
        goToFieldCount > 0
    }

    /// 基準の時点からシートかパス入力欄（移動先シートの入力欄を含む）が増えていれば、移動先シートが出たとみなす。
    public func indicatesSheetShown(since baseline: GoToSheetScan) -> Bool {
        sheetCount > baseline.sheetCount
            || pathFieldCount > baseline.pathFieldCount
            || goToFieldCount > baseline.goToFieldCount
    }

    /// placeholder がパスの入力欄を示すか（「パス」「Path」「Go to」を含むか。大文字小文字は区別しない）。
    public static func isPathFieldPlaceholder(_ placeholder: String) -> Bool {
        let lowercased = placeholder.lowercased()
        return placeholderKeywords.contains { lowercased.contains($0) }
    }

    /// root（パネルのウィンドウ）の子孫を幅優先で集計する。
    /// - Parameters:
    ///   - search: 探索の上限。既定は DSN-001 §2.2 と同じ深さ 6・400 要素。起点の子のシートだけを辿るときは、深さに
    ///     `OpenPanelCriteria.maxSheetNestingDepth` を足す（`PanelTreeTraversal.hostSearch(_:)`）。
    ///   - cutoff: 打ち切り条件。role / children / placeholder の各呼び出し（AX 操作）の直前に確かめる。
    ///   - role: 要素のロール。1 要素につき 1 回だけ呼ぶ。
    ///   - children: 要素の子。ファイル一覧など `prunedRoles` の要素には呼ばない。
    ///   - placeholder: 入力欄の placeholder。入力欄のロールの要素にだけ呼ぶ。
    ///   - identifier: 入力欄の AXIdentifier。入力欄のロールの要素にだけ呼ぶ。
    ///   - sheetsOnly: true なら起点の子のシートとウィンドウだけを辿る（`OpenPanelCriteria.isHostChildToSearch(role:)`）。起点がホストのウィンドウのとき（`isHostWindow(_:…)`）に使う。
    ///     ⌘⇧G を待つ間の繰り返しの集計で、起点の判定（AX の往復）を毎回しないよう呼び出し側で一度だけ判定する。
    /// - Throws: 打ち切り条件に達したら、それ以降の AX 操作をせずに `ScanCutoff.Reached`。
    public static func scan<Node>(
        from root: Node,
        search: BoundedBreadthFirstSearch = BoundedBreadthFirstSearch(),
        cutoff: ScanCutoff = .never,
        role: (Node) -> String?,
        children: (Node) -> [Node],
        placeholder: (Node) -> String?,
        identifier: (Node) -> String? = { _ in nil },
        sheetsOnly: Bool = false
    ) throws -> GoToSheetScan {
        // ロールの読み取り（AX の往復）を 1 要素 1 回にするため、子を列挙するときにロールも読んで組にする
        let rootElement = ScannedElement(node: root, role: nil, isRoot: true)
        var counts: [ScannedKind: Int] = [:]
        _ = try (sheetsOnly ? PanelTreeTraversal.hostSearch(search) : search).descendants(
            of: rootElement,
            children: { element in
                if let elementRole = element.role, prunedRoles.contains(elementRole) {
                    return []
                }
                try cutoff.throwIfReached()
                let scanned = try children(element.node).map { child in
                    try cutoff.throwIfReached()
                    return ScannedElement(node: child, role: role(child))
                }
                return sheetsOnly && element.isRoot ? scanned.filter { OpenPanelCriteria.isHostChildToSearch(role: $0.role) } : scanned
            },
            where: { element in
                guard let kind = try classify(element, cutoff: cutoff, placeholder: placeholder, identifier: identifier) else {
                    return false
                }
                counts[kind, default: 0] += 1
                return true
            }
        )
        return GoToSheetScan(
            sheetCount: counts[.sheet, default: 0],
            pathFieldCount: counts[.pathField, default: 0],
            goToFieldCount: counts[.goToField, default: 0]
        )
    }

    /// 起点がパネルでない（ホストのウィンドウの）か。パネルがシートとして付いたブラウザのウィンドウなどで、`scan` の
    /// `sheetsOnly` に渡し、ホストのツールバーやタブで探索の上限を使い切らないようにする（`PanelTreeTraversal` の `pruneOutsidePanel` と同じ）。
    /// - Throws: 打ち切り条件に達したら、それ以降の AX 操作をせずに `ScanCutoff.Reached`。
    public static func isHostWindow<Node>(
        _ root: Node,
        cutoff: ScanCutoff = .never,
        role: (Node) -> String?,
        subrole: (Node) -> String?,
        identifier: (Node) -> String?
    ) throws -> Bool {
        try !PanelTreeTraversal.classifyRoot(root, cutoff: cutoff, role: role, subrole: subrole, identifier: identifier).isPanel
    }

    /// 移動先シートの入力欄は AXIdentifier で見分け、placeholder は読まない（macOS 13 以降の入力欄には placeholder が無い）。
    private static func classify<Node>(
        _ element: ScannedElement<Node>,
        cutoff: ScanCutoff,
        placeholder: (Node) -> String?,
        identifier: (Node) -> String?
    ) throws -> ScannedKind? {
        guard let elementRole = element.role else { return nil }
        if elementRole == sheetRole {
            return .sheet
        }
        guard pathFieldRoles.contains(elementRole) else { return nil }
        try cutoff.throwIfReached()
        if identifier(element.node) == GoToFieldSearch.pathFieldIdentifier {
            return .goToField
        }
        try cutoff.throwIfReached()
        guard let text = placeholder(element.node), isPathFieldPlaceholder(text) else { return nil }
        return .pathField
    }
}

/// 探索中の要素と、列挙時に読み取ったロールの組。
private struct ScannedElement<Node> {
    let node: Node
    let role: String?
    var isRoot = false
}

/// 集計する要素の種類。
private enum ScannedKind: Hashable {
    case sheet
    case pathField
    case goToField
}
