package io.github.augztn.pocketlink.ssdbridge

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class McpApprovalCoordinatorTest {
    private class FakeClock(var now: Long = 1_000L) {
        fun read(): Long = now
    }

    private fun args() = JSONObject().put("documentId", "doc-7").put("overwrite", false)

    @Test fun sensitiveApprovalRequiresExplicitLocalApproval() {
        val clock = FakeClock()
        val coordinator = McpApprovalCoordinator(clock::read)
        assertNull(coordinator.issueSensitiveApproval("client-a", "export_file", args(), false))
        assertNotNull(coordinator.issueSensitiveApproval("client-a", "export_file", args(), true))
    }

    @Test fun grantIsBoundToClientToolAndExactArguments() {
        val coordinator = McpApprovalCoordinator()
        val grant = coordinator.issueSensitiveApproval("client-a", "export_file", args(), true)!!
        assertFalse(coordinator.consumeSensitiveApproval(grant.id, "client-b", "export_file", args()))
        assertFalse(coordinator.consumeSensitiveApproval(grant.id, "client-a", "delete_file", args()))
        assertFalse(coordinator.consumeSensitiveApproval(grant.id, "client-a", "export_file",
            JSONObject().put("documentId", "doc-8").put("overwrite", false)))
    }

    @Test fun grantsAreOneUse() {
        val coordinator = McpApprovalCoordinator()
        val grant = coordinator.issueSensitiveApproval("client-a", "export_file", args(), true)!!
        assertTrue(coordinator.consumeSensitiveApproval(grant.id, "client-a", "export_file", args()))
        assertFalse(coordinator.consumeSensitiveApproval(grant.id, "client-a", "export_file", args()))
    }

    @Test fun objectKeyOrderDoesNotChangeArgumentBinding() {
        val coordinator = McpApprovalCoordinator()
        val grant = coordinator.issueSensitiveApproval("client-a", "export_file", args(), true)!!
        val reordered = JSONObject().put("overwrite", false).put("documentId", "doc-7")
        assertTrue(coordinator.consumeSensitiveApproval(grant.id, "client-a", "export_file", reordered))
    }

    @Test fun pendingGrantsAreBoundedAcrossBothGrantTypes() {
        val coordinator = McpApprovalCoordinator()
        val grants = (0 until McpApprovalCoordinator.MAX_PENDING_GRANTS).map {
            coordinator.issueSensitiveApproval("client-a", "export_file", args(), true)!!
        }

        assertNull(coordinator.issueSensitiveApproval("client-a", "export_file", args(), true))
        assertNull(coordinator.issueDeviceConfirmation("client-a", "delete_file", args(), true))
        assertTrue(coordinator.consumeSensitiveApproval(grants.first().id, "client-a", "export_file", args()))
        assertNotNull(coordinator.issueDeviceConfirmation("client-a", "delete_file", args(), true))
    }

    @Test fun expiredPendingGrantsArePrunedBeforeAdmission() {
        val clock = FakeClock()
        val coordinator = McpApprovalCoordinator(clock::read, grantLifetimeMillis = 100)
        repeat(McpApprovalCoordinator.MAX_PENDING_GRANTS) {
            assertNotNull(coordinator.issueSensitiveApproval("client-a", "export_file", args(), true))
        }
        clock.now += 100
        assertNotNull(coordinator.issueDeviceConfirmation("client-a", "delete_file", args(), true))
    }

    @Test fun expiredGrantCannotBeConsumed() {
        val clock = FakeClock()
        val coordinator = McpApprovalCoordinator(clock::read, grantLifetimeMillis = 100)
        val grant = coordinator.issueSensitiveApproval("client-a", "export_file", args(), true)!!
        clock.now += 100
        assertFalse(coordinator.consumeSensitiveApproval(grant.id, "client-a", "export_file", args()))
    }

    @Test fun destructiveConfirmationIsSeparateAndRequired() {
        val coordinator = McpApprovalCoordinator()
        val approval = coordinator.issueSensitiveApproval("client-a", "delete_file", args(), true)!!
        assertNull(coordinator.issueDeviceConfirmation("client-a", "delete_file", args(), false))
        val confirmation = coordinator.issueDeviceConfirmation("client-a", "delete_file", args(), true)!!
        assertTrue(coordinator.consumeSensitiveApproval(approval.id, "client-a", "delete_file", args()))
        assertTrue(coordinator.consumeDeviceConfirmation(confirmation.id, "client-a", "delete_file", args()))
    }

    @Test fun pendingApprovalRequiresLocalApprovalAndIsBoundToOriginalRequest() {
        val coordinator = McpApprovalCoordinator()
        val request = coordinator.requestApproval("client-a", "export_file", args())!!
        assertEquals(1, coordinator.listPendingApprovals().size)
        assertNull(coordinator.approvePendingRequest(request.id, false))
        assertNotNull(coordinator.approvePendingRequest(request.id, true))
        assertFalse(coordinator.consumePendingApproval(request.id, "client-b", "export_file", args()))
        assertEquals(0, coordinator.listPendingApprovals().size)
    }

    @Test fun approvedPendingRequestCanBeConsumedExactlyOnce() {
        val coordinator = McpApprovalCoordinator()
        val request = coordinator.requestApproval("client-a", "export_file", args())!!
        assertNotNull(coordinator.approvePendingRequest(request.id, true))
        assertTrue(coordinator.consumePendingApproval(request.id, "client-a", "export_file", args()))
        assertFalse(coordinator.consumePendingApproval(request.id, "client-a", "export_file", args()))
    }

    @Test fun rejectingOrRevokingClientRemovesPendingRequests() {
        val coordinator = McpApprovalCoordinator()
        val rejected = coordinator.requestApproval("client-a", "export_file", args())!!
        assertTrue(coordinator.rejectPendingRequest(rejected.id))
        val revoked = coordinator.requestApproval("client-a", "export_file", args())!!
        coordinator.revokeClient("client-a")
        assertFalse(coordinator.consumePendingApproval(revoked.id, "client-a", "export_file", args()))
    }

    @Test fun revokingClientInvalidatesOutstandingGrants() {
        val coordinator = McpApprovalCoordinator()
        val grant = coordinator.issueSensitiveApproval("client-a", "export_file", args(), true)!!
        coordinator.revokeClient("client-a")
        assertFalse(coordinator.consumeSensitiveApproval(grant.id, "client-a", "export_file", args()))
    }

    @Test(expected = IllegalArgumentException::class)
    fun grantLifetimeCannotExceedFiveMinutes() {
        McpApprovalCoordinator(grantLifetimeMillis = 300_001)
    }
}
