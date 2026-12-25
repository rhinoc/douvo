import Foundation

/// Deterministic CJK-Latin / CJK-digit spacing ("Pangu spacing").
///
/// Inserts a single ASCII space between Han characters and adjacent ASCII letters,
/// digits, numeric suffixes (`50%`, `25℃`), tech suffixes (`C++`, `C#`), and currency
/// prefixes (`$100`, `¥99`), while keeping URLs, emails, file paths, code blocks,
/// inline code, CJK punctuation, newlines, and Japanese text untouched.
enum TextSpacingFormatter {
    private enum ProtectedSpanKind {
        case code
        case token
    }

    private struct ProtectedSpan {
        let range: Range<Int>
        let kind: ProtectedSpanKind
    }

    static func applyCJKLatinSpacing(to text: String) -> String {
        guard !text.isEmpty else { return text }

        // Fast-path scan: skip pure English, pure Chinese, and Japanese (contains Kana).
        var hasHan = false
        var hasASCIIAlnum = false
        var kanaCount = 0
        for scalar in text.unicodeScalars {
            if isHanScalar(scalar) {
                hasHan = true
            } else if isASCIIAlnumScalar(scalar) {
                hasASCIIAlnum = true
            } else if isJapaneseKanaScalar(scalar) {
                kanaCount += 1
                if kanaCount >= 2 {
                    return text
                }
            }
        }
        guard hasHan && hasASCIIAlnum else { return text }

        let chars = Array(text)
        let spans = detectProtectedSpans(in: chars)

        var output = String()
        output.reserveCapacity(text.count + 16)

        var spanIndex = 0
        var i = 0
        let count = chars.count

        while i < count {
            if spanIndex < spans.count && spans[spanIndex].range.lowerBound == i {
                let span = spans[spanIndex]
                if span.kind == .token,
                   i > 0,
                   isHanCharacter(chars[i - 1]),
                   let firstChar = chars[span.range].first,
                   !firstChar.isWhitespace,
                   let lastOutput = output.last,
                   !lastOutput.isWhitespace
                {
                    output.append(" ")
                }

                for idx in span.range {
                    output.append(chars[idx])
                }

                let nextIdx = span.range.upperBound
                if span.kind == .token,
                   nextIdx < count,
                   isHanCharacter(chars[nextIdx]),
                   let lastChar = chars[span.range].last,
                   shouldSpaceAfterProtectedToken(chars: chars, endIndex: nextIdx - 1, lastChar: lastChar)
                {
                    output.append(" ")
                }

                i = nextIdx
                spanIndex += 1
                continue
            }

            let curr = chars[i]
            if i > 0,
               let lastOutput = output.last,
               !lastOutput.isWhitespace,
               !curr.isWhitespace,
               shouldInsertSpace(chars: chars, at: i)
            {
                output.append(" ")
            }

            output.append(curr)
            i += 1
        }

        return output
    }

    // MARK: - Boundary Rules

    private static func shouldInsertSpace(chars: [Character], at index: Int) -> Bool {
        let prev = chars[index - 1]
        let curr = chars[index]

        // Han -> ASCII letter/digit
        if isHanCharacter(prev) && isASCIIAlnumCharacter(curr) {
            return true
        }

        // ASCII letter/digit -> Han
        if isASCIIAlnumCharacter(prev) && isHanCharacter(curr) {
            return true
        }

        // Han -> currency prefix followed by ASCII digit (e.g. 花了$100 -> 花了 $100)
        if isHanCharacter(prev),
           isCurrencyPrefix(curr),
           index + 1 < chars.count,
           isASCIIDigit(chars[index + 1])
        {
            return true
        }

        // Attached suffix after ASCII alnum -> Han (e.g. 50%左右, 25℃左右, C++代码, C#开发)
        if isHanCharacter(curr) && isAttachedSuffixBoundary(chars: chars, suffixIndex: index - 1) {
            return true
        }

        return false
    }

    private static func shouldSpaceAfterProtectedToken(
        chars: [Character],
        endIndex: Int,
        lastChar: Character
    ) -> Bool {
        if isASCIIAlnumCharacter(lastChar) {
            return true
        }
        return isAttachedSuffixBoundary(chars: chars, suffixIndex: endIndex)
    }

    private static func isAttachedSuffixBoundary(chars: [Character], suffixIndex: Int) -> Bool {
        guard suffixIndex >= 1 else { return false }
        let suffix = chars[suffixIndex]
        let before = chars[suffixIndex - 1]

        // Numeric suffixes: %, ‰, ℃, ℉ (e.g. 50%左右, 25℃左右)
        if (suffix == "%" || suffix == "‰" || suffix == "℃" || suffix == "℉"),
           isASCIIDigit(before)
        {
            return true
        }

        // C# / F#
        if suffix == "#", isASCIILetter(before) {
            return true
        }

        // C++
        if suffix == "+",
           before == "+",
           suffixIndex >= 2,
           isASCIILetter(chars[suffixIndex - 2])
        {
            return true
        }

        return false
    }

    // MARK: - Protected Span Detection

    private static func detectProtectedSpans(in chars: [Character]) -> [ProtectedSpan] {
        var spans: [ProtectedSpan] = []
        var i = 0
        let count = chars.count

        while i < count {
            // 1. Fenced code block (``` ... ```)
            if chars[i] == "`", let end = matchFencedCodeBlock(in: chars, from: i) {
                spans.append(ProtectedSpan(range: i..<end, kind: .code))
                i = end
                continue
            }

            // 2. Inline code (`...`)
            if chars[i] == "`", let end = matchInlineCode(in: chars, from: i) {
                spans.append(ProtectedSpan(range: i..<end, kind: .code))
                i = end
                continue
            }

            // 3. URL (https://, http://, ftp://, file://, www.)
            if let end = matchURL(in: chars, from: i) {
                spans.append(ProtectedSpan(range: i..<end, kind: .token))
                i = end
                continue
            }

            // 4. Email address (local@domain.tld)
            if let end = matchEmail(in: chars, from: i) {
                spans.append(ProtectedSpan(range: i..<end, kind: .token))
                i = end
                continue
            }

            // 5. File path (~/..., ./..., ../..., /seg/..., C:\...)
            if let end = matchFilePath(in: chars, from: i) {
                spans.append(ProtectedSpan(range: i..<end, kind: .token))
                i = end
                continue
            }

            i += 1
        }

        return spans
    }

    private static func matchFencedCodeBlock(in chars: [Character], from start: Int) -> Int? {
        guard start + 2 < chars.count,
              chars[start] == "`",
              chars[start + 1] == "`",
              chars[start + 2] == "`"
        else {
            return nil
        }

        var fenceLen = 3
        while start + fenceLen < chars.count && chars[start + fenceLen] == "`" {
            fenceLen += 1
        }

        var i = start + fenceLen
        while i < chars.count {
            if chars[i] == "`" {
                var closeLen = 0
                while i + closeLen < chars.count && chars[i + closeLen] == "`" {
                    closeLen += 1
                }
                if closeLen >= fenceLen {
                    return i + closeLen
                }
                i += closeLen
            } else {
                i += 1
            }
        }
        return chars.count
    }

    private static func matchInlineCode(in chars: [Character], from start: Int) -> Int? {
        guard chars[start] == "`" else { return nil }
        var tickCount = 0
        while start + tickCount < chars.count && chars[start + tickCount] == "`" {
            tickCount += 1
        }
        if tickCount >= 3 { return nil }

        var i = start + tickCount
        while i < chars.count {
            if chars[i] == "\n" {
                return nil
            }
            if chars[i] == "`" {
                var closeCount = 0
                while i + closeCount < chars.count && chars[i + closeCount] == "`" {
                    closeCount += 1
                }
                if closeCount == tickCount {
                    return i + closeCount
                }
                i += closeCount
            } else {
                i += 1
            }
        }
        return nil
    }

    private static func matchURL(in chars: [Character], from start: Int) -> Int? {
        let prefixes = ["https://", "http://", "ftp://", "file://", "www."]
        var matchedPrefixLen = 0
        for prefix in prefixes {
            if hasCaseInsensitivePrefix(chars, at: start, prefix: prefix) {
                if prefix == "www.", start > 0, isASCIIAlnumCharacter(chars[start - 1]) || chars[start - 1] == "." {
                    continue
                }
                matchedPrefixLen = prefix.count
                break
            }
        }
        guard matchedPrefixLen > 0 else { return nil }

        var i = start + matchedPrefixLen
        while i < chars.count && isASCIIURLCharacter(chars[i]) {
            i += 1
        }

        // Trim trailing sentence punctuation while keeping balanced parentheses.
        while i > start + matchedPrefixLen {
            let last = chars[i - 1]
            if last == ")" {
                let openCount = chars[start..<i].filter { $0 == "(" }.count
                let closeCount = chars[start..<i].filter { $0 == ")" }.count
                if closeCount > openCount {
                    i -= 1
                    continue
                }
                break
            }
            if last == "." || last == "," || last == ";" || last == ":" || last == "!" || last == "?" || last == "]" || last == "'" || last == "\"" || last == ">" {
                i -= 1
            } else {
                break
            }
        }

        return i > start + matchedPrefixLen ? i : nil
    }

    private static func matchEmail(in chars: [Character], from start: Int) -> Int? {
        guard isEmailLocalChar(chars[start]) else { return nil }
        if start > 0 && (isASCIIAlnumCharacter(chars[start - 1]) || chars[start - 1] == "@" || chars[start - 1] == ".") {
            return nil
        }

        var i = start
        while i < chars.count && isEmailLocalChar(chars[i]) {
            i += 1
        }
        guard i > start, i < chars.count, chars[i] == "@" else { return nil }
        let atIndex = i
        i += 1

        let domainStart = i
        var dotCount = 0
        while i < chars.count && isEmailDomainChar(chars[i]) {
            if chars[i] == "." { dotCount += 1 }
            i += 1
        }

        while i > domainStart && chars[i - 1] == "." {
            i -= 1
            dotCount -= 1
        }

        guard dotCount >= 1, i > atIndex + 3 else { return nil }
        // Require a valid alphabetic TLD of length >= 2.
        if let lastDot = chars[domainStart..<i].lastIndex(of: ".") {
            let tldRange = (lastDot + 1)..<i
            guard tldRange.count >= 2,
                  chars[tldRange].allSatisfy(isASCIILetter)
            else {
                return nil
            }
        } else {
            return nil
        }

        return i
    }

    private static func matchFilePath(in chars: [Character], from start: Int) -> Int? {
        // Don't start a path inside an ASCII word.
        if start > 0 && isASCIIAlnumCharacter(chars[start - 1]) {
            return nil
        }

        let isTildePath = start + 1 < chars.count && chars[start] == "~" && chars[start + 1] == "/"
        let isDotSlashPath = start + 1 < chars.count && chars[start] == "." && chars[start + 1] == "/"
        let isParentSlashPath = start + 2 < chars.count && chars[start] == "." && chars[start + 1] == "." && chars[start + 2] == "/"
        let isWindowsPath = start + 2 < chars.count
            && isASCIILetter(chars[start])
            && chars[start + 1] == ":"
            && chars[start + 2] == "\\"
        let isUnixAbsolutePath = chars[start] == "/" && start + 1 < chars.count && isPathLeadChar(chars[start + 1])

        guard isTildePath || isDotSlashPath || isParentSlashPath || isWindowsPath || isUnixAbsolutePath else {
            return nil
        }

        var i = start
        var slashCount = 0
        var hasExtension = false

        while i < chars.count {
            let ch = chars[i]
            if ch == "/" || ch == "\\" {
                slashCount += 1
                i += 1
                continue
            }

            if isASCIIPathChar(ch) {
                i += 1
                // If we just completed an ASCII file extension like `.pdf` / `.swift` and the
                // next character is Han (not followed by a path separator), end the path here
                // so trailing Chinese prose isn't swallowed into the file path.
                if i < chars.count,
                   isHanCharacter(chars[i]),
                   endsWithASCIIFileExtension(chars: chars, start: start, end: i)
                {
                    hasExtension = true
                    break
                }
                continue
            }

            if isHanCharacter(ch) {
                // Only allow Han inside a path segment when we are immediately after a path
                // separator or continuing a Han segment (e.g. `/桌面/报告2026.pdf`), never after
                // an ASCII segment like `/Users/rhinoc/Desktop看看`.
                let prevIsSeparatorOrHan = i > start && (
                    chars[i - 1] == "/" || chars[i - 1] == "\\" || isHanCharacter(chars[i - 1])
                )
                if slashCount >= 1 && prevIsSeparatorOrHan {
                    i += 1
                    continue
                }
                break
            }

            break
        }

        // Trim trailing punctuation like `.` or `,`
        while i > start && (chars[i - 1] == "." || chars[i - 1] == "," || chars[i - 1] == ":" || chars[i - 1] == ";") {
            i -= 1
        }

        if !hasExtension {
            hasExtension = endsWithASCIIFileExtension(chars: chars, start: start, end: i)
        }

        // Require Unix `/` paths to have at least two slashes (`/Users/name`) or a file extension (`/foo.txt`)
        // so ordinary slashes like `中文/English` are never treated as paths.
        if isUnixAbsolutePath {
            guard slashCount >= 2 || hasExtension else { return nil }
        }

        return i > start + 1 ? i : nil
    }

    private static func endsWithASCIIFileExtension(chars: [Character], start: Int, end: Int) -> Bool {
        var dotIndex = end - 1
        var extLen = 0
        while dotIndex > start && isASCIIAlnumCharacter(chars[dotIndex]) && extLen < 10 {
            dotIndex -= 1
            extLen += 1
        }
        guard extLen >= 1, extLen <= 8, dotIndex > start, chars[dotIndex] == "." else {
            return false
        }
        let beforeDot = chars[dotIndex - 1]
        return isASCIIAlnumCharacter(beforeDot) || isHanCharacter(beforeDot) || beforeDot == "_" || beforeDot == "-"
    }

    private static func hasCaseInsensitivePrefix(
        _ chars: [Character],
        at start: Int,
        prefix: String
    ) -> Bool {
        let prefixChars = Array(prefix)
        guard start + prefixChars.count <= chars.count else { return false }
        for offset in 0..<prefixChars.count {
            if chars[start + offset].lowercased() != String(prefixChars[offset]) {
                return false
            }
        }
        return true
    }

    // MARK: - Character Classification

    private static func isHanCharacter(_ ch: Character) -> Bool {
        ch.unicodeScalars.contains(where: isHanScalar)
    }

    private static func isHanScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)       // CJK Unified Ideographs
            || (0x3400...0x4DBF).contains(v)       // CJK Extension A
            || (0xF900...0xFAFF).contains(v)       // CJK Compatibility Ideographs
            || (0x20000...0x2EBEF).contains(v)     // CJK Extensions B–F
            || (0x30000...0x323AF).contains(v)     // CJK Extensions G–H
    }

    private static func isJapaneseKanaScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x3040...0x309F).contains(v)       // Hiragana
            || (0x30A0...0x30FF).contains(v)       // Katakana
            || (0xFF66...0xFF9D).contains(v)       // Halfwidth Katakana
    }

    private static func isASCIIAlnumCharacter(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let scalar = ch.unicodeScalars.first else {
            return false
        }
        return isASCIIAlnumScalar(scalar)
    }

    private static func isASCIIAlnumScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x30...0x39).contains(v)           // 0-9
            || (0x41...0x5A).contains(v)           // A-Z
            || (0x61...0x7A).contains(v)           // a-z
    }

    private static func isASCIIDigit(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let v = ch.unicodeScalars.first?.value else {
            return false
        }
        return (0x30...0x39).contains(v)
    }

    private static func isASCIILetter(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let v = ch.unicodeScalars.first?.value else {
            return false
        }
        return (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v)
    }

    private static func isCurrencyPrefix(_ ch: Character) -> Bool {
        ch == "$" || ch == "¥" || ch == "€" || ch == "£"
    }

    private static func isASCIIURLCharacter(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let v = ch.unicodeScalars.first?.value else {
            return false
        }
        if isASCIIAlnumScalar(ch.unicodeScalars.first!) { return true }
        switch v {
        case 0x21, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x2B,
             0x2C, 0x2D, 0x2E, 0x2F, 0x3A, 0x3B, 0x3D, 0x3F, 0x40, 0x5B,
             0x5D, 0x5F, 0x7E:
            return true
        default:
            return false
        }
    }

    private static func isEmailLocalChar(_ ch: Character) -> Bool {
        isASCIIAlnumCharacter(ch) || ch == "." || ch == "_" || ch == "%" || ch == "+" || ch == "-"
    }

    private static func isEmailDomainChar(_ ch: Character) -> Bool {
        isASCIIAlnumCharacter(ch) || ch == "." || ch == "-"
    }

    private static func isPathLeadChar(_ ch: Character) -> Bool {
        isASCIIAlnumCharacter(ch) || ch == "." || ch == "_" || ch == "-"
    }

    private static func isASCIIPathChar(_ ch: Character) -> Bool {
        isASCIIAlnumCharacter(ch) || ch == "." || ch == "_" || ch == "-" || ch == "~" || ch == ":"
    }
}
