import XCTest
@testable import VagrantCore

final class KnownFailureTests: XCTestCase {
    func testDetectsVMwarePortCollision() {
        // Terminal output: \r\n line ends, hard-wrapped message.
        let output = """
        ==> celery: Fixed port collision for 22 => 2222. Now on port 2249.\r
        ==> celery: Starting the VMware VM...\r
        ==> celery: Waiting for the VM to receive an address...\r
        Some of the defined forwarded ports would collide with existing\r
        forwarded ports on VMware network devices. This can be due to\r
        existing Vagrant-managed VMware machines, or due to manually\r
        configured port forwarding with VMware. Please fix the following\r
        port collisions and try again:\r
        \r
        2249\r

        """
        let failure = KnownFailure.detect(in: output)
        XCTAssertEqual(failure, .forwardedPortCollision(ports: [2249]))
        XCTAssertEqual(failure?.recoversByRetrying, true)
        XCTAssertTrue(failure?.explanation.contains("2249") ?? false)
    }

    func testListsEveryCollidingPort() {
        let output = "forwarded ports would collide with existing forwarded ports on VMware network devices. "
            + "Please fix the following port collisions and try again:\n\n2249, 8081\n"
        XCTAssertEqual(KnownFailure.detect(in: output), .forwardedPortCollision(ports: [2249, 8081]))
    }

    func testDetectsMachineLock() {
        let failure = KnownFailure.detect(in: "but another process is already\nexecuting an action on")
        XCTAssertEqual(failure, .machineLocked)
        XCTAssertEqual(failure?.recoversByRetrying, false)
    }

    func testUnknownFailuresAreNotRecognized() {
        XCTAssertNil(KnownFailure.detect(in: "The provider 'vmware_desktop' could not be found"))
        XCTAssertNil(KnownFailure.detect(in: "==> celery: Fixed port collision for 22 => 2222. Now on port 2249."))
    }

    func testStartQueueLetsOneThroughAtATime() {
        var queue = StartQueue<String>()
        XCTAssertTrue(queue.enter("a"))
        XCTAssertFalse(queue.enter("b"))
        XCTAssertFalse(queue.enter("c"))
        XCTAssertFalse(queue.enter("b"), "asking twice doesn't queue twice")
        XCTAssertEqual(queue.waiting, ["b", "c"])

        XCTAssertEqual(queue.leave("a"), "b")
        XCTAssertNil(queue.leave("a"), "leaving twice changes nothing")
        XCTAssertEqual(queue.leave("b"), "c")
        XCTAssertNil(queue.leave("c"))
        XCTAssertNil(queue.holder)
        XCTAssertTrue(queue.enter("d"))
    }

    func testLeavingWhileWaitingGivesUpTheTurn() {
        var queue = StartQueue<String>()
        _ = queue.enter("a")
        _ = queue.enter("b")
        _ = queue.enter("c")
        XCTAssertNil(queue.leave("b"))
        XCTAssertEqual(queue.leave("a"), "c")
    }

    func testOnlyUpAndReloadClaimForwardedPorts() {
        XCTAssertTrue(VagrantClient.claimsForwardedPorts(["up", "abc86ca"]))
        XCTAssertTrue(VagrantClient.claimsForwardedPorts(["reload", "abc86ca"]))
        XCTAssertFalse(VagrantClient.claimsForwardedPorts(["halt", "abc86ca"]))
        XCTAssertFalse(VagrantClient.claimsForwardedPorts(["ssh", "abc86ca", "-c", "up"]))
    }

    func testPortsAreClaimedOnceTheMachineBoots() {
        XCTAssertFalse(VagrantClient.hasClaimedForwardedPorts("==> celery: Waiting for the VM to receive an address..."))
        XCTAssertTrue(VagrantClient.hasClaimedForwardedPorts(
            "==> celery: Forwarding ports...\r\n    celery: -- 22 => 2249\r\n==> celery: Waiting for machine to boot. This may take"))
    }
}
