import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parents[1] / "migrations" / "lambda"))
from control_plane_access import _contract, _grant_state, service_identity


class ControlPlaneAccessContractTests(unittest.TestCase):
    ARN = "arn:aws:iam::277352717693:role/uonify/uonify-dev-backend-InstanceRole-q80a3NMRwmMP"
    TENANT = "9095f990-c1f7-4ccb-953d-f84083331bd6"

    def test_service_identity_is_stable_and_non_login(self):
        first = service_identity(self.ARN)
        self.assertEqual(first, service_identity(self.ARN))
        self.assertTrue(first[1].endswith("@service.invalid"))
        self.assertNotIn("InstanceRole", first[1])

    def test_mutation_requires_traceable_approval(self):
        with self.assertRaisesRegex(ValueError, "approval"):
            _contract({"operation": "apply", "tenant_id": self.TENANT, "principal_arn": self.ARN})

    def test_wrong_account_or_role_is_rejected(self):
        for arn in (self.ARN.replace("277352717693", "111111111111"),
                    self.ARN.replace("role/uonify/", "role/other/")):
            with self.assertRaisesRegex(ValueError, "role ARN"):
                service_identity(arn)

    def test_inspect_contract_is_read_only_and_needs_no_approval(self):
        contract = _contract({"operation": "inspect", "tenant_id": self.TENANT, "principal_arn": self.ARN})
        self.assertEqual(contract[0:2], ("inspect", self.TENANT))

    def test_grant_states_do_not_conflate_absent_and_revoked(self):
        self.assertEqual(_grant_state(False, [], [], [], []), "absent")
        self.assertEqual(_grant_state(False, [(1,)], [], [], []), "partial")
        self.assertEqual(_grant_state(False, [], [], [], [("REVOKED", "installation.control")]), "revoked")
        self.assertEqual(_grant_state(True, [], [], [], []), "active")


if __name__ == "__main__":
    unittest.main()
