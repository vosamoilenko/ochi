import Foundation
import Testing

@testable import OchiCLI

@Suite("The nclip symlink") struct NClipInstallTests {
    private func sandbox(_ directories: [String]) throws -> (root: URL, candidates: [String]) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "nclip-install-\(UUID().uuidString)", directoryHint: .isDirectory)
        for name in directories {
            try FileManager.default.createDirectory(
                at: root.appending(path: name), withIntermediateDirectories: true
            )
        }
        return (root, directories.map { root.appending(path: $0).path })
    }

    private func binary(in root: URL) throws -> String {
        let path = root.appending(path: "nclip-source")
        try Data().write(to: path)
        return path.path
    }

    @Test func itPrefersTheSharedDirectoryWhenItCanWriteThere() throws {
        let box = try sandbox(["usr-local-bin", "dot-local-bin"])
        let source = try binary(in: box.root)
        let result = Install.link(
            source: source,
            candidates: box.candidates,
            path: box.candidates.joined(separator: ":")
        )
        guard case let .linked(at, from, onPath) = result else {
            return #expect(Bool(false), "expected a link, got \(result.message)")
        }
        #expect(at == box.candidates[0] + "/nclip")
        #expect(from == source)
        #expect(onPath)
    }

    @Test func itFallsBackToAWritableDirectoryRatherThanDemandingSudo() throws {
        let box = try sandbox(["usr-local-bin", "dot-local-bin"])
        let source = try binary(in: box.root)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555], ofItemAtPath: box.candidates[0]
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: box.candidates[0]
            )
        }
        let result = Install.link(
            source: source,
            candidates: box.candidates,
            path: box.candidates.joined(separator: ":")
        )
        guard case let .linked(at, _, _) = result else {
            return #expect(Bool(false), "expected a link, got \(result.message)")
        }
        #expect(at == box.candidates[1] + "/nclip")
    }

    @Test func asecondInstallRepointsRatherThanAddingASecondCopy() throws {
        let box = try sandbox(["usr-local-bin", "dot-local-bin"])
        let first = try binary(in: box.root)
        _ = Install.link(source: first, candidates: box.candidates, path: "")

        let second = box.root.appending(path: "nclip-rebuilt")
        try Data().write(to: second)
        let result = Install.link(source: second.path, candidates: box.candidates, path: "")
        guard case let .linked(at, from, _) = result else {
            return #expect(Bool(false), "expected a link, got \(result.message)")
        }
        #expect(at == box.candidates[0] + "/nclip")
        #expect(from == second.path)
        #expect(!FileManager.default.fileExists(atPath: box.candidates[1] + "/nclip"))
    }

    @Test func linkingTheSameBinaryTwiceIsANoOp() throws {
        let box = try sandbox(["usr-local-bin"])
        let source = try binary(in: box.root)
        _ = Install.link(source: source, candidates: box.candidates, path: "")
        guard case .alreadyLinked = Install.link(
            source: source, candidates: box.candidates, path: ""
        ) else {
            return #expect(Bool(false), "expected the second install to be a no-op")
        }
    }

    @Test func aLinkOffThePathSaysSo() throws {
        let box = try sandbox(["usr-local-bin"])
        let source = try binary(in: box.root)
        let result = Install.link(source: source, candidates: box.candidates, path: "/usr/bin:/bin")
        guard case let .linked(_, _, onPath) = result else {
            return #expect(Bool(false), "expected a link, got \(result.message)")
        }
        #expect(!onPath)
        #expect(result.message.contains("not on your PATH"))
    }

    @Test func arealFileIsNeverReplaced() throws {
        let box = try sandbox(["usr-local-bin"])
        let source = try binary(in: box.root)
        try Data("#!/bin/sh\n".utf8).write(to: URL(fileURLWithPath: box.candidates[0] + "/nclip"))
        let result = Install.link(source: source, candidates: box.candidates, path: "")
        #expect(result.isFailure)
        #expect(result.message.contains("not a symlink"))
    }

    @Test func uninstallTakesEveryLinkItCanReach() throws {
        let box = try sandbox(["usr-local-bin", "dot-local-bin"])
        let source = try binary(in: box.root)
        for directory in box.candidates {
            try FileManager.default.createSymbolicLink(
                atPath: directory + "/nclip", withDestinationPath: source
            )
        }
        guard case let .removed(paths) = Install.unlink(candidates: box.candidates) else {
            return #expect(Bool(false), "expected a removal")
        }
        #expect(paths.count == 2)
        for directory in box.candidates {
            #expect(!FileManager.default.fileExists(atPath: directory + "/nclip"))
        }
        guard case .nothingToRemove = Install.unlink(candidates: box.candidates) else {
            return #expect(Bool(false), "expected nothing left to remove")
        }
    }

    @Test func thePathComparisonIgnoresTrailingSlashes() {
        #expect(Install.isOnPath("/usr/local/bin", path: "/bin:/usr/local/bin/:/sbin"))
        #expect(Install.isOnPath("/usr/local/bin/", path: "/usr/local/bin"))
        #expect(!Install.isOnPath("/usr/local/bin", path: "/usr/local/binary"))
        #expect(!Install.isOnPath("/usr/local/bin", path: ""))
    }
}
