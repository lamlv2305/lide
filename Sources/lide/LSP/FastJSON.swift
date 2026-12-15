import Foundation
import YYJSON

/// JSON bytes to the values JSONSerialization gives: NSNumber for numbers and booleans, NSNull, String, [Any], [String: Any].
/// So every `as? Int`, `as? Bool`, `as? [Int]` reads the same as before.
enum FastJSON {
    static func parse(_ data: Data) -> Any? {
        data.withUnsafeBytes { raw -> Any? in
            guard let base = raw.baseAddress else { return nil }
            // no in-situ flag: yyjson does not write to the bytes, the char * is only its signature
            guard let doc = yyjson_read_opts(UnsafeMutablePointer(mutating: base.assumingMemoryBound(to: CChar.self)), raw.count, 0, nil, nil) else { return nil }
            defer { yyjson_doc_free(doc) }
            return yyjson_doc_get_root(doc).flatMap { value($0, depth: 0) }
        }
    }

    private static func string(_ v: UnsafeMutablePointer<yyjson_val>) -> String {
        String(decoding: UnsafeRawBufferPointer(start: yyjson_get_str(v), count: yyjson_get_len(v)), as: UTF8.self)
    }

    /// nil past 512 levels: the reader thread has a small stack and the bytes come from another program.
    private static func value(_ v: UnsafeMutablePointer<yyjson_val>, depth: Int) -> Any? {
        if yyjson_is_str(v) { return string(v) }
        guard depth < 512 else { return nil }
        if yyjson_is_obj(v) {
            var d = [String: Any](minimumCapacity: yyjson_obj_size(v))
            var it = yyjson_obj_iter()
            _ = yyjson_obj_iter_init(v, &it)
            while let k = yyjson_obj_iter_next(&it) { guard let e = value(yyjson_obj_iter_get_val(k), depth: depth + 1) else { return nil }; d[string(k)] = e }
            return d
        }
        if yyjson_is_arr(v) {
            var a: [Any] = []
            a.reserveCapacity(yyjson_arr_size(v))
            var it = yyjson_arr_iter()
            _ = yyjson_arr_iter_init(v, &it)
            while let e = yyjson_arr_iter_next(&it) { guard let x = value(e, depth: depth + 1) else { return nil }; a.append(x) }
            return a
        }
        if yyjson_is_sint(v) { return NSNumber(value: yyjson_get_sint(v)) }
        if yyjson_is_uint(v) { let u = yyjson_get_uint(v); return u <= UInt64(Int64.max) ? NSNumber(value: Int64(u)) : NSNumber(value: u) }
        if yyjson_is_real(v) { return NSNumber(value: yyjson_get_real(v)) }
        if yyjson_is_bool(v) { return NSNumber(value: yyjson_get_bool(v)) }
        return NSNull()
    }
}
