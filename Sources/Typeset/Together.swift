import Foundation

// An issue that several people work on at once, as the Mac, the browser and the server all understand it: what
// changed between two states of it, and how changes made at the same time go together. This is the Mac's side of
// `public/ts/together.js` in Newsroom, and the two have to agree to the letter: `--together` runs the cases in
// Newsroom's `test/together.json` through this one.

/// An issue as JSON, taken as it is: what this build doesn't know about stays in it.
enum J {
    case null, bool(Bool), num(Double), str(String), arr([J]), obj([String: J])

    init(_ any: Any) {
        switch any {
        case let s as String: self = .str(s)
        case let n as NSNumber: self = CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .num(n.doubleValue)
        case let a as [Any]: self = .arr(a.map(J.init))
        case let o as [String: Any]: self = .obj(o.mapValues(J.init))
        default: self = .null
        }
    }
    /// The layout's seed, more than a browser's numbers hold, travels as text.
    static func read(_ data: Data, seed: Bool = false) -> J? {
        var data = data
        if seed, var s = String(data: data, encoding: .utf8), let r = s.range(of: #""seed"\s*:\s*\d{16,}"#, options: .regularExpression) {
            s.replaceSubrange(r, with: "\"seed\":\"" + s[r].filter(\.isNumber) + "\"")
            data = Data(s.utf8)
        }
        return (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)).map(J.init)
    }
    var any: Any {
        switch self {
        case .null: NSNull()
        case .bool(let b): b
        case .num(let n): n == n.rounded() && abs(n) < 9e15 ? NSNumber(value: Int64(n)) : NSNumber(value: n)
        case .str(let s): s
        case .arr(let a): a.map(\.any)
        case .obj(let o): o.mapValues(\.any)
        }
    }
    func data(seed: Bool = false) -> Data {
        let d = (try? JSONSerialization.data(withJSONObject: any, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data()
        guard seed, var s = String(data: d, encoding: .utf8), let r = s.range(of: #""seed":"\d+""#, options: .regularExpression) else { return d }
        s.replaceSubrange(r, with: "\"seed\":" + s[r].filter(\.isNumber))
        return Data(s.utf8)
    }

    subscript(_ k: String) -> J? { if case .obj(let o) = self { o[k] } else { nil } }
    var string: String? { if case .str(let s) = self { s } else { nil } }
    var number: Double? { if case .num(let n) = self { n } else { nil } }
    var int: Int? { number.map { Int($0) } }
    var list: [J]? { if case .arr(let a) = self { a } else { nil } }
    var object: [String: J]? { if case .obj(let o) = self { o } else { nil } }
    func with(_ k: String, _ v: J?) -> J { guard case .obj(var o) = self else { return self }; o[k] = v; return .obj(o) }
}

/// Text is the same when its letters are, not when it only looks it (Swift's own == takes é for e and an accent).
private func same(_ a: String, _ b: String) -> Bool { a.utf8.count == b.utf8.count && a.utf8.elementsEqual(b.utf8) }

extension J: Equatable {
    static func == (a: J, b: J) -> Bool {
        switch (a, b) {
        case (.null, .null): true
        case (.bool(let x), .bool(let y)): x == y
        case (.num(let x), .num(let y)): x == y
        case (.str(let x), .str(let y)): same(x, y)
        case (.arr(let x), .arr(let y)): x.count == y.count && zip(x, y).allSatisfy { $0 == $1 }
        case (.obj(let x), .obj(let y)): x.count == y.count && x.allSatisfy { k, v in y[k].map { v == $0 } ?? false }
        default: false
        }
    }
}

/// Writing in a text: so many letters left, so many taken out, or some put in. Counted in UTF-16, as everybody does.
enum TextStep: Equatable { case keep(Int), drop(Int), put([UInt16]) }

/// One step of a change; each names its place by keys, a list's elements by their ids.
enum Step {
    case set([String], J)
    case clear([String])
    case text([String], [TextStep])
    case insert([String], id: String, after: String?, at: Int, J)
    case move([String], id: String, after: String?, at: Int)
    case remove([String], id: String)

    var path: [String] {
        switch self {
        case .set(let p, _), .clear(let p), .text(let p, _), .insert(let p, _, _, _, _), .move(let p, _, _, _), .remove(let p, _): p
        }
    }
    var json: J {
        let p = J.arr(path.map(J.str)), at = { (s: String?) in s.map(J.str) ?? J.null }
        switch self {
        case .set(_, let v): return .arr([.str("s"), p, v])
        case .clear: return .arr([.str("d"), p])
        case .text(_, let t): return .arr([.str("t"), p, .arr(t.map {
            switch $0 { case .keep(let n): .num(Double(n)); case .drop(let n): .num(Double(-n)); case .put(let s): .str(String(decoding: s, as: UTF16.self)) } })])
        case .insert(_, let id, let after, let n, let v): return .arr([.str("i"), p, .str(id), at(after), .num(Double(n)), v])
        case .move(_, let id, let after, let n): return .arr([.str("m"), p, .str(id), at(after), .num(Double(n))])
        case .remove(_, let id): return .arr([.str("r"), p, .str(id)])
        }
    }
    init?(_ j: J) {
        guard let l = j.list, l.count >= 2, let kind = l[0].string, let path = l[1].list?.compactMap(\.string) else { return nil }
        switch (kind, l.count) {
        case ("s", 3): self = .set(path, l[2])
        case ("d", _): self = .clear(path)
        case ("t", 3): self = .text(path, (l[2].list ?? []).map { c in
            if let s = c.string { return .put(Array(s.utf16)) }
            let n = c.int ?? 0; return n < 0 ? .drop(-n) : .keep(n) })
        case ("i", 6): self = .insert(path, id: l[2].string ?? "", after: l[3].string, at: l[4].int ?? 0, l[5])
        case ("m", 5): self = .move(path, id: l[2].string ?? "", after: l[3].string, at: l[4].int ?? 0)
        case ("r", 3): self = .remove(path, id: l[2].string ?? "")
        default: return nil
        }
    }
    static func list(_ j: J?) -> [Step] { (j?.list ?? []).compactMap(Step.init) }
}

enum Merge {
    private static let texts: Set<String> = ["headline", "kicker", "teaser", "author", "authorTitle", "pullQuote", "jump", "caption", "credit", "title", "text"]
    /// Which step is open is each person's own.
    private static let own: Set<String> = ["stage"]

    /// What an element of a list goes by.
    static func key(_ e: J) -> String? {
        guard case .obj(let o) = e else { return nil }
        if let s = o["id"]?.string { return s }
        return o["number"]?.number.map { whole($0) }
    }
    private static func whole(_ n: Double) -> String { n == n.rounded() && abs(n) < 9e15 ? String(Int64(n)) : "\(n)" }
    private static func keys(_ l: [J]) -> [String]? {
        var out: [String] = [], seen: Set<String> = []
        for e in l { guard let k = key(e), seen.insert(k).inserted else { return nil }; out.append(k) }
        return out
    }
    private static func body(_ v: J) -> String? {
        guard let l = v.list else { return nil }
        let s = l.compactMap(\.string)
        return s.count == l.count ? s.joined(separator: "\n") : nil
    }

    // MARK: text

    private static func high(_ c: UInt16) -> Bool { c >= 0xD800 && c < 0xDC00 }
    private static func low(_ c: UInt16) -> Bool { c >= 0xDC00 && c < 0xE000 }
    static func textDiff(_ x: String, _ y: String) -> [TextStep] {
        let a = Array(x.utf16), b = Array(y.utf16), most = min(a.count, b.count)
        var i = 0, j = 0
        while i < most, a[i] == b[i] { i += 1 }
        if i > 0, high(a[i - 1]) { i -= 1 }                          // a character in two halves stays whole
        while j < most - i, a[a.count - 1 - j] == b[b.count - 1 - j] { j += 1 }
        if j > 0, low(a[a.count - j]) { j -= 1 }
        var out: [TextStep] = []
        if i > 0 { out.append(.keep(i)) }
        if a.count - i - j > 0 { out.append(.drop(a.count - i - j)) }
        if b.count - i - j > 0 { out.append(.put(Array(b[i..<(b.count - j)]))) }
        return out
    }
    static func textApply(_ s: String, _ t: [TextStep]) -> String {
        let a = Array(s.utf16)
        var at = 0, out: [UInt16] = []
        for c in t {
            switch c {
            case .put(let x): out += x
            case .keep(let n): out += a[min(at, a.count)..<min(at + n, a.count)]; at += n
            case .drop(let n): at += n
            }
        }
        if at < a.count { out += a[at...] }
        return String(decoding: out, as: UTF16.self)
    }
    /// `a` as it goes after `b`, both made from one text. Where both put something in one place, `first` has a's before b's.
    static func textTransform(_ a: [TextStep], _ b: [TextStep], first: Bool) -> [TextStep] {
        var out: [TextStep] = []
        func add(_ c: TextStep) {
            switch (out.last, c) {
            case (_, .keep(0)), (_, .drop(0)): return
            case (.keep(let n), .keep(let m)): out[out.count - 1] = .keep(n + m)
            case (.drop(let n), .drop(let m)): out[out.count - 1] = .drop(n + m)
            case (.put(let s), .put(let t)): out[out.count - 1] = .put(s + t)
            default: out.append(c)
            }
        }
        var k = 0, left: TextStep? = b.first
        func next() { k += 1; left = k < b.count ? b[k] : nil }
        for c in a {
            var n = 0, keeps = true
            switch c {
            case .put(let s):
                if !first { while case .put(let x)? = left { add(.keep(x.count)); next() } }
                add(.put(s))
                continue
            case .keep(let m): n = m
            case .drop(let m): n = m; keeps = false
            }
            while n > 0 {
                switch left {
                case .put(let x): add(.keep(x.count)); next()
                case .keep(let m):
                    let d = min(n, m)
                    add(keeps ? .keep(d) : .drop(d)); n -= d
                    if d == m { next() } else { left = .keep(m - d) }
                case .drop(let m):
                    let d = min(n, m)
                    n -= d
                    if d == m { next() } else { left = .drop(m - d) }
                case nil: add(keeps ? .keep(n) : .drop(n)); n = 0
                }
            }
        }
        while case .keep? = out.last { out.removeLast() }
        return out
    }

    // MARK: what changed

    /// The places in `list` that are in order already: those needn't be moved.
    private static func staying(_ list: [Int]) -> Set<Int> {
        var ends: [Int] = [], prev = [Int](repeating: -1, count: list.count)
        for i in list.indices {
            var lo = 0, hi = ends.count
            while lo < hi { let mid = (lo + hi) / 2; if list[ends[mid]] < list[i] { lo = mid + 1 } else { hi = mid } }
            prev[i] = lo > 0 ? ends[lo - 1] : -1
            if lo == ends.count { ends.append(i) } else { ends[lo] = i }
        }
        var out: Set<Int> = [], i = ends.last ?? -1
        while i >= 0 { out.insert(i); i = prev[i] }
        return out
    }

    static func diff(_ a: J, _ b: J) -> [Step] {
        var out: [Step] = []
        fields(a.object ?? [:], b.object ?? [:], [], &out, top: true)
        return out
    }
    private static func fields(_ a: [String: J], _ b: [String: J], _ path: [String], _ out: inout [Step], top: Bool) {
        for k in Set(a.keys).union(b.keys).sorted() {
            if top, own.contains(k) { continue }
            let here = path + [k]
            // a picture's name stays: somebody may be putting it back
            guard let y = b[k] else { if path.first != "$media", k != "$media" { out.append(.clear(here)) }; continue }
            guard let x = a[k] else { out.append(.set(here, y)); continue }
            if x == y { continue }
            if texts.contains(k), let s = x.string, let t = y.string { out.append(.text(here, textDiff(s, t))) }
            else if k == "body", let s = body(x), let t = body(y) { if !same(s, t) { out.append(.text(here, textDiff(s, t))) } }
            else if case .obj(let p) = x, case .obj(let q) = y { fields(p, q, here, &out, top: false) }
            else if case .arr(let p) = x, case .arr(let q) = y { list(p, q, here, &out) }
            else { out.append(.set(here, y)) }
        }
    }
    private static func list(_ x: [J], _ y: [J], _ path: [String], _ out: inout [Step]) {
        guard let p = keys(x), let q = keys(y) else { out.append(.set(path, .arr(y))); return }
        let was = Dictionary(uniqueKeysWithValues: p.enumerated().map { ($1, $0) })
        // nothing in it is what it was (a paper laid out afresh): one value
        if !p.isEmpty, !q.isEmpty, !q.contains(where: { was[$0] != nil }) { out.append(.set(path, .arr(y))); return }
        let now = Set(q)
        for k in p where !now.contains(k) { out.append(.remove(path, id: k)) }
        let both = q.enumerated().compactMap { i, k in was[k].map { (i, $0) } }, stay = staying(both.map(\.1))
        let still = Set(both.enumerated().filter { stay.contains($0.offset) }.map(\.element.0))
        for (i, k) in q.enumerated() {
            let after = i > 0 ? q[i - 1] : nil
            if was[k] == nil { out.append(.insert(path, id: k, after: after, at: i, y[i])) }
            else if !still.contains(i) { out.append(.move(path, id: k, after: after, at: i)) }
        }
        for (i, j) in both where x[j] != y[i] { fields(x[j].object ?? [:], y[i].object ?? [:], path + [q[i]], &out, top: false) }
    }

    // MARK: making it

    static func apply(_ doc: J, _ ops: [Step]) -> J { ops.reduce(doc) { one($0, $1, 0) } }

    private static func one(_ at: J, _ op: Step, _ depth: Int) -> J {
        let path = op.path, isList: Bool
        switch op { case .insert, .move, .remove: isList = true; default: isList = false }
        if depth < path.count - 1 || (isList && depth < path.count) {
            // on the way there; somewhere that isn't there any more is left at that
            let k = path[depth]
            if case .arr(var l) = at {
                guard let i = l.firstIndex(where: { key($0) == k }) else { return at }
                l[i] = one(l[i], op, depth + 1)
                return .arr(l)
            }
            guard case .obj(var o) = at, let v = o[k] else { return at }
            o[k] = one(v, op, depth + 1)
            return .obj(o)
        }
        if !isList {
            guard case .obj(var o) = at, let k = path.last else { return at }
            switch op {
            case .set(_, let v): o[k] = v
            case .clear: o[k] = nil
            case .text(_, let t):
                guard let v = o[k] else { return at }
                if let s = v.string { o[k] = .str(textApply(s, t)) }
                else if let s = body(v) { o[k] = .arr(lines(textApply(s, t)).map(J.str)) }
            default: break
            }
            return .obj(o)
        }
        guard case .arr(var l) = at else { return at }
        func place(_ e: J, after: String?, at n: Int) {
            guard let after else { l.insert(e, at: 0); return }
            l.insert(e, at: l.firstIndex { key($0) == after }.map { $0 + 1 } ?? min(n, l.count))
        }
        switch op {
        case .remove(_, let id): if let i = l.firstIndex(where: { key($0) == id }) { l.remove(at: i) }
        case .move(_, let id, let after, let n): if let i = l.firstIndex(where: { key($0) == id }) { let e = l.remove(at: i); place(e, after: after, at: n) }
        case .insert(_, let id, let after, let n, let e): if let i = l.firstIndex(where: { key($0) == id }) { l[i] = e } else { place(e, after: after, at: n) }
        default: break
        }
        return .arr(l)
    }
    /// Split at each line feed and nowhere else: to Swift a return and a line feed together are one letter.
    private static func lines(_ s: String) -> [String] { s.utf16.split(separator: 0x0A, omittingEmptySubsequences: false).map { String($0) ?? "" } }

    // MARK: two at once

    private static func under(_ p: [String], _ above: [String]) -> Bool { p.starts(with: above) }

    /// Change `a` as it goes after `b`, both made from one state. Only writing has to be moved along: a value that both
    /// set is whoever's comes last, and what's done to something that's gone does nothing.
    static func transform(_ a: [Step], _ b: [Step], first: Bool) -> [Step] {
        a.compactMap { op in
            guard case .text(let path, var t) = op else { return op }
            for o in b {
                switch o {
                case .text(let p, let u): if p == path { t = textTransform(t, u, first: first) }
                case .set(let p, _), .clear(let p): if under(path, p) { return nil }
                default: break
                }
            }
            return t.isEmpty ? nil : .text(path, t)
        }
    }

    /// What `mine` and `theirs`, each made from `was`, come to together. Where both changed one value it's mine that
    /// stands, or, with `give`, theirs: taking back something of one's own takes back nothing of anybody else's.
    static func merge3(_ was: J, _ theirs: J, _ mine: J, give: Bool = false) -> J {
        let t = diff(was, theirs)
        var m = diff(was, mine)
        if give {
            m = m.filter { o in
                switch o {
                case .set(let p, _), .clear(let p):
                    return !t.contains { x in switch x { case .set(let q, _), .clear(let q), .text(let q, _): under(q, p) || under(p, q); default: false } }
                case .move(let p, let id, _, _):
                    return !t.contains { if case .move(let q, let other, _, _) = $0 { q == p && other == id } else { false } }
                default: return true
                }
            }
        }
        return apply(theirs, transform(m, t, first: false))
    }

    /// A number for a state, by which two copies of it are known to be the same. Places are taken to a thousandth.
    static func sum(_ doc: J) -> UInt32 {
        var h: UInt32 = 0x811C9DC5
        func put(_ s: String) { for c in s.utf16 { h = (h ^ UInt32(c)) &* 0x01000193 } }
        func walk(_ v: J) {
            switch v {
            case .str(let s): put("\""); put(s)
            case .num(let n): put("#"); put(whole((n * 1000 + 0.5).rounded(.down)))
            case .bool(let b): put(b ? "y" : "n")
            case .null: put("0")
            case .arr(let l): put("["); l.forEach(walk); put("]")
            case .obj(let o): put("{"); for k in o.keys.sorted() { put(k); walk(o[k]!) }; put("}")
            }
        }
        walk(doc)
        return h
    }
}

/// One person's end of it: what the server has said so far (`base`), the change on its way there, and what's been done
/// since (the window's state less those two).
struct Together {
    struct Sent { var seq: Int; var ops: [Step]; var rev: Int }
    let client: String
    private(set) var base: J
    private(set) var ahead: J
    private(set) var rev: Int
    private(set) var seq: Int
    private(set) var sent: Sent?

    init(client: String, base: J, rev: Int = 0, seq: Int = 0, sent: Sent? = nil) {
        self.client = client; self.base = base; self.rev = rev; self.seq = seq; self.sent = sent
        ahead = sent.map { Merge.apply(base, $0.ops) } ?? base
    }
    /// What's to be sent next, given the window's state; nil while something is on its way or there's nothing.
    mutating func next(_ mine: J) -> Sent? {
        guard sent == nil else { return nil }
        let ops = Merge.diff(base, mine)
        guard !ops.isEmpty else { return nil }
        seq += 1
        sent = Sent(seq: seq, ops: ops, rev: rev)
        ahead = Merge.apply(base, ops)
        return sent
    }
    func waiting(_ mine: J) -> Bool { sent != nil || !Merge.diff(base, mine).isEmpty }
    /// A change the server has put in its place: somebody's, or (nil) the one sent from here. Gives the window's new state,
    /// or nil when one before it was missed.
    mutating func heard(_ r: Int, _ ops: [Step]?, _ mine: J) -> J? {
        guard r == rev + 1 else { return nil }
        rev = r
        guard let ops else { base = ahead; sent = nil; return mine }
        let since = Merge.diff(ahead, mine), over = sent.map { Merge.transform(ops, $0.ops, first: true) } ?? ops
        base = Merge.apply(base, ops)
        if var s = sent { s.ops = Merge.transform(s.ops, ops, first: false); s.rev = r; sent = s; ahead = Merge.apply(base, s.ops) } else { ahead = base }
        return since.isEmpty ? ahead : Merge.apply(ahead, Merge.transform(since, over, first: false))
    }
    /// The whole of it as the server has it, on arriving or coming back. `last`: the last change of ours it had.
    mutating func whole(_ r: Int, _ doc: J, last: Int, _ mine: J) -> J {
        let was = sent.map { last >= $0.seq } == true ? ahead : base
        let out = Merge.merge3(was, doc, mine)
        rev = r; base = doc; ahead = doc; sent = nil; seq = max(seq, last)
        return out
    }
}

/// `Typeset --together <file>`: Newsroom's cases, `test/together.json`, run through this side of it.
enum TogetherCheck {
    static func run(_ args: [String]) -> Int32 {
        guard let path = args.last, let d = FileManager.default.contents(atPath: path), let all = J.read(d)?.list else { print("no cases at \(args.last ?? "")"); return 1 }
        var bad = 0
        for (i, c) in all.enumerated() {
            let was = c["was"]!, a = c["a"]!, b = c["b"]!, A = Merge.diff(was, a), B = Merge.diff(was, b)
            let after = Merge.apply(was, A)
            let checks: [(String, Bool)] = [
                ("a", J.arr(A.map(\.json)) == c["A"]!), ("b", J.arr(B.map(\.json)) == c["B"]!), ("read back", J.arr(Step.list(c["A"]).map(\.json)) == c["A"]!),
                ("after", after == c["after"]!), ("ab", J.arr(Merge.transform(A, B, first: true).map(\.json)) == c["ab"]!), ("ba", J.arr(Merge.transform(B, A, first: false).map(\.json)) == c["ba"]!),
                ("merged", Merge.merge3(was, a, b) == c["merged"]!), ("back", Merge.merge3(a, Merge.apply(a, Merge.transform(B, A, first: false)), was, give: true) == c["back"]!), ("sum", Double(Merge.sum(a)) == c["sum"]!.number!)]
            for (name, ok) in checks where !ok { bad += 1; if bad < 12 { print("FAIL case \(i): \(name)") } }
        }
        print("\(all.count) cases, \(bad) wrong")
        return bad == 0 && !all.isEmpty ? 0 : 1
    }
}
