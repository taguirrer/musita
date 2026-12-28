import Foundation
import Testing
@testable import DictationCore

@Suite struct UpdatePolicyTests {
    typealias Policy = UpdatePolicy
    let now = Date(timeIntervalSince1970: 1_000_000)

    func checkout(branch: String = "main", dirty: Bool = false, head: String = "aaa", remote: String? = "bbb",
                  fastForward: Bool = true, onABranch: Bool = true) -> Policy.Checkout {
        Policy.Checkout(branch: branch, hasLocalChanges: dirty, head: head, remote: remote, remoteContainsHead: fastForward,
                        headIsOnABranch: onABranch)
    }

    @Test func looksAgainAfterTheInterval() {
        #expect(Policy.isDue(lastCheck: nil, now: now))
        #expect(!Policy.isDue(lastCheck: now.addingTimeInterval(-3600), now: now))
        #expect(Policy.isDue(lastCheck: now.addingTimeInterval(-Policy.interval), now: now))
        // The clock went back: don't wait for it to catch up.
        #expect(Policy.isDue(lastCheck: now.addingTimeInterval(3600), now: now))
    }

    @Test func untrackedFilesDontCountAsChanges() {
        #expect(!Policy.hasLocalChanges(porcelain: ""))
        #expect(!Policy.hasLocalChanges(porcelain: "?? notes.txt\n?? scratch/\n"))
        #expect(Policy.hasLocalChanges(porcelain: " M README.md\n"))
        #expect(Policy.hasLocalChanges(porcelain: "?? notes.txt\nA  Sources/New.swift\n"))
    }

    @Test func updatesWhenMainHasNewCommits() {
        #expect(Policy.decide(checkout(), running: "aaa", failed: nil, manual: false) == .update(commit: "bbb", pull: true))
    }

    @Test func staysWhenNothingIsNew() {
        #expect(Policy.decide(checkout(remote: "aaa"), running: "aaa", failed: nil, manual: false) == .upToDate)
        // A build from before the commit was recorded: nothing to compare with, so nothing to do.
        #expect(Policy.decide(checkout(remote: "aaa"), running: nil, failed: nil, manual: false) == .upToDate)
    }

    @Test func buildsACheckoutPulledButNeverBuilt() {
        #expect(Policy.decide(checkout(remote: "aaa"), running: "old", failed: nil, manual: false) == .update(commit: "aaa", pull: false))
    }

    @Test func leavesAnUnsafeCheckoutAlone() {
        #expect(Policy.decide(checkout(branch: "feature"), running: "aaa", failed: nil, manual: true)
                == .refuse(.otherBranch(branch: "feature", wanted: "main")))
        #expect(Policy.decide(checkout(dirty: true), running: "aaa", failed: nil, manual: true) == .refuse(.localChanges))
        #expect(Policy.decide(checkout(fastForward: false), running: "aaa", failed: nil, manual: true) == .refuse(.diverged(branch: "main")))
        #expect(Policy.decide(checkout(branch: "HEAD", dirty: true), running: "aaa", failed: nil, manual: true) == .refuse(.localChanges))
        // A detached commit no branch has would be lost by moving.
        #expect(Policy.decide(checkout(branch: "HEAD", fastForward: false, onABranch: false), running: "aaa", failed: nil, manual: true)
                == .refuse(.commitsOffBranch))
    }

    @Test func followsTheChosenBranch() {
        #expect(Policy.decide(checkout(branch: "beta"), branch: "beta", running: "aaa", failed: nil, manual: false)
                == .update(commit: "bbb", pull: true))
        #expect(Policy.decide(checkout(branch: "main"), branch: "beta", running: "aaa", failed: nil, manual: false)
                == .refuse(.otherBranch(branch: "main", wanted: "beta")))
        #expect(Policy.decide(checkout(remote: nil), branch: "gone", running: "aaa", failed: nil, manual: false)
                == .refuse(.noSuchBranch("gone")))
    }

    @Test func movesADetachedCheckoutToTheChosenBranch() {
        // Behind the branch, or on another branch's commit: nothing is lost by moving.
        #expect(Policy.decide(checkout(branch: "HEAD"), branch: "main", running: "aaa", failed: nil, manual: false)
                == .update(commit: "bbb", pull: true))
        #expect(Policy.decide(checkout(branch: "HEAD", fastForward: false), branch: "beta", running: "aaa", failed: nil, manual: false)
                == .update(commit: "bbb", pull: true))
        #expect(Policy.decide(checkout(branch: "HEAD", remote: "aaa"), running: "aaa", failed: nil, manual: false) == .upToDate)
    }

    @Test func listsOriginsBranchesDefaultFirst() {
        let refs = """
        refs/remotes/origin/HEAD
        refs/remotes/origin/auto-update
        refs/remotes/origin/claude/fix-b
        refs/remotes/origin/main
        refs/remotes/upstream/other
        """
        #expect(Policy.branches(refs: refs) == ["main", "auto-update", "claude/fix-b"])
        #expect(Policy.branches(refs: "") == [])
    }

    @Test func triesAFailedBuildAgainOnlyWhenAsked() {
        #expect(Policy.decide(checkout(), running: "aaa", failed: "bbb", manual: false) == .refuse(.failedBefore(commit: "bbb")))
        #expect(Policy.decide(checkout(), running: "aaa", failed: "bbb", manual: true) == .update(commit: "bbb", pull: true))
        // A newer commit may fix it.
        #expect(Policy.decide(checkout(remote: "ccc"), running: "aaa", failed: "bbb", manual: false) == .update(commit: "ccc", pull: true))
    }

    @Test func waitsForAQuietMomentToInstall() {
        #expect(!Policy.canInstall(busy: true, lastDictation: nil, now: now))
        #expect(Policy.canInstall(busy: false, lastDictation: nil, now: now))
        #expect(!Policy.canInstall(busy: false, lastDictation: now.addingTimeInterval(-10), now: now))
        #expect(Policy.canInstall(busy: false, lastDictation: now.addingTimeInterval(-120), now: now))
        // Still fixing the last message by hand: closing now would lose what is learned from it.
        #expect(!Policy.canInstall(busy: false, editing: true, lastDictation: now.addingTimeInterval(-120), now: now))
    }
}
