import Foundation

enum EvidenceDER {
    struct Node {
        let tag: UInt8
        let encoded: Data
        let value: Data

        func children(_ expectedTag: UInt8) throws -> [Node] {
            guard tag == expectedTag else { throw EvidenceError.malformedTimestamp }
            var input = value[...]
            var nodes: [Node] = []
            while !input.isEmpty {
                guard nodes.count < 128 else { throw EvidenceError.malformedTimestamp }
                nodes.append(try EvidenceDER.next(&input))
            }
            return nodes
        }

        func unsignedInteger() throws -> Data {
            guard tag == 0x02, let first = value.first, first < 0x80,
                  value.count == 1 || first != 0 || value[1] >= 0x80 else {
                throw EvidenceError.malformedTimestamp
            }
            return first == 0 && value.count > 1 ? Data(value.dropFirst()) : value
        }

        func oid() throws -> String {
            guard tag == 0x06, (1...128).contains(value.count) else { throw EvidenceError.malformedTimestamp }
            var parts: [UInt64] = []
            var number: UInt64 = 0
            var pending = false
            for byte in value {
                guard pending || byte != 0x80, number <= UInt64.max >> 7 else {
                    throw EvidenceError.malformedTimestamp
                }
                number = (number << 7) | UInt64(byte & 0x7f)
                pending = byte >= 0x80
                if !pending {
                    parts.append(number)
                    number = 0
                }
            }
            guard !pending, let first = parts.first else { throw EvidenceError.malformedTimestamp }
            let arc = min(first / 40, 2)
            return ([arc, first - 40 * arc] + parts.dropFirst()).map(String.init).joined(separator: ".")
        }
    }

    static func parse(_ data: Data) throws -> Node {
        var input = data[...]
        let node = try next(&input)
        guard input.isEmpty else { throw EvidenceError.malformedTimestamp }
        return node
    }

    static func next(_ input: inout Data.SubSequence) throws -> Node {
        let original = input
        let start = input.startIndex
        guard input.count >= 2, let tag = input.popFirst(), tag & 0x1f != 0x1f,
              let initialLength = input.popFirst() else { throw EvidenceError.malformedTimestamp }
        var length = Int(initialLength)
        if initialLength >= 0x80 {
            let byteCount = Int(initialLength & 0x7f)
            guard (1...4).contains(byteCount), input.count >= byteCount, input.first != 0 else {
                throw EvidenceError.malformedTimestamp
            }
            length = 0
            for byte in input.prefix(byteCount) { length = (length << 8) | Int(byte) }
            input = input.dropFirst(byteCount)
            guard length >= 128 else { throw EvidenceError.malformedTimestamp }
        }
        guard length <= input.count else { throw EvidenceError.malformedTimestamp }
        let value = Data(input.prefix(length))
        input = input.dropFirst(length)
        return Node(tag: tag, encoded: Data(original[start..<input.startIndex]), value: value)
    }

    static func wrap(_ tag: UInt8, _ value: Data) -> Data {
        var length = value.count
        if length < 128 { return Data([tag, UInt8(length)]) + value }
        var lengthBytes: [UInt8] = []
        while length > 0 {
            lengthBytes.insert(UInt8(length & 0xff), at: 0)
            length >>= 8
        }
        return Data([tag, 0x80 | UInt8(lengthBytes.count)] + lengthBytes) + value
    }

    static func integer(_ magnitude: Data) -> Data {
        let bytes = Data(magnitude.drop(while: { $0 == 0 }))
        guard let first = bytes.first else { return wrap(0x02, Data([0])) }
        return wrap(0x02, first < 0x80 ? bytes : Data([0]) + bytes)
    }

    static func encodeOID(_ dotted: String) throws -> Data {
        let parts = dotted.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.count <= 64 else { throw EvidenceError.invalidService }
        var arcs: [UInt64] = []
        for part in parts {
            guard !part.isEmpty,
                  part == "0" || !part.hasPrefix("0"),
                  let value = UInt64(part) else {
                throw EvidenceError.invalidService
            }
            arcs.append(value)
        }
        let first = arcs[0]
        let second = arcs[1]
        guard first <= 2, (first < 2 && second < 40) || (first == 2 && second <= UInt64.max - 80) else {
            throw EvidenceError.invalidService
        }
        var content = Data()
        func appendBase128(_ value: UInt64) {
            var chunks: [UInt8] = [UInt8(value & 0x7f)]
            var rem = value >> 7
            while rem > 0 {
                chunks.insert(UInt8(rem & 0x7f) | 0x80, at: 0)
                rem >>= 7
            }
            content.append(contentsOf: chunks)
        }
        appendBase128(first * 40 + second)
        for arc in arcs.dropFirst(2) {
            appendBase128(arc)
        }
        return wrap(0x06, content)
    }
}
