// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// JSON Merge Patch (RFC 7386): how the settings program sends changes. A patch is a JSON object;
// a member that is `null` removes the key, an object member is merged into the object of the
// target, anything else (numbers, strings, arrays: the fuzzy pinyin group list) replaces.
//
// The settings model never composes two patches (composing "remove x" then "set x to an object"
// has no single merge patch). It keeps the document the user wants and the document the backend
// confirmed, and sends `MergePatch.diff(from:to:)` of the two.

import Foundation

enum MergePatch {
    /// RFC 7386 `MergePatch(Target, Patch)`.
    static func apply(_ patch: JSONValue, to target: JSONValue) -> JSONValue {
        guard case let .object(changes) = patch else { return patch }
        var members = target.objectValue ?? [:]
        for (key, change) in changes {
            if change == .null {
                members[key] = nil
            } else {
                members[key] = apply(change, to: members[key] ?? .object([:]))
            }
        }
        return .object(members)
    }

    /// The smallest patch that turns `from` into `to`, or nil when they are equal. Both are
    /// documents (no nulls).
    static func diff(from: JSONValue, to: JSONValue) -> JSONValue? {
        if from == to { return nil }
        guard case let .object(old) = from, case let .object(new) = to else { return to }
        var changes: [String: JSONValue] = [:]
        for (key, value) in new {
            if let before = old[key] {
                if let change = diff(from: before, to: value) { changes[key] = change }
            } else {
                changes[key] = value
            }
        }
        for key in old.keys where new[key] == nil { changes[key] = .null }
        return changes.isEmpty ? nil : .object(changes)
    }

    /// The paths a patch writes: every member that is not an object with members (a value, a
    /// `null` or an array), as a key path. An empty object member creates an empty object.
    static func leafPaths(of patch: JSONValue) -> [[String]] {
        var paths: [[String]] = []
        func walk(_ value: JSONValue, _ prefix: [String]) {
            if case let .object(members) = value, !members.isEmpty {
                for key in members.keys.sorted() { walk(members[key]!, prefix + [key]) }
            } else if !prefix.isEmpty {
                paths.append(prefix)
            }
        }
        walk(patch, [])
        return paths
    }
}
