"""TEST ONLY: synthetic CLI fixture; no installed provider is ever invoked."""
import copy
import json
import subprocess
import sys
import unittest
import uuid
from unittest.mock import patch
import client_adapter as adapter

class ClientAdapterTests(unittest.TestCase):
    def setUp(self):
        self.request = {
            "provider": "codex", "projectID": "fixture-only", "agentID": "fake-model",
            "sessionID": str(uuid.uuid4()), "requestID": str(uuid.uuid4()),
            "coordinatorID": "fake-coordinator", "model": "fixture-model", "body": "TEST ONLY",
        }
        self.request["authorization"] = {
            **{key: self.request[key] for key in adapter.BOUND},
            "singleRequest": True, "purpose": "status", "allowNetwork": False,
            "allowCommands": False, "allowWrites": False,
        }
        self.request["delivery"] = {
            "id": self.request["requestID"], "projectID": "fixture-only",
            "agentID": "fake-model", "coordinatorID": "fake-coordinator",
        }

    def test_production_no_launch_even_if_cli_present(self):
        with patch("client_adapter.shutil.which", return_value="/mock/codex"):
            response = adapter.dispatch(self.request)
        self.assertTrue(response["cliAvailable"])
        self.assertFalse(response["headlessSupported"])
        self.assertFalse(response["connected"])
        self.assertFalse(response["launched"])
        self.assertIsNone(response["reply"])

    def test_all_binding_fields_are_required(self):
        for key in adapter.BOUND:
            item = copy.deepcopy(self.request)
            del item[key]
            with self.subTest(key=key), self.assertRaises(ValueError):
                adapter.validate(item)

    def test_injection_and_unbound_requests_rejected(self):
        for key, value in [("agentID", "../"), ("sessionID", "--last"), ("model", "--dangerously-bypass-approvals-and-sandbox"), ("projectID", "x; touch /tmp/x")]:
            item = copy.deepcopy(self.request)
            item[key] = value
            item["authorization"][key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                adapter.validate(item)
        for key in ("authorization", "delivery"):
            item = copy.deepcopy(self.request)
            item[key]["agentID"] = "different"
            with self.subTest(key=key), self.assertRaises(ValueError):
                adapter.validate(item)

    def test_unsafe_flags_and_costs_rejected(self):
        for key in ("allowNetwork", "allowCommands", "allowWrites"):
            request = copy.deepcopy(self.request)
            request["authorization"][key] = True
            with self.subTest(key=key), self.assertRaises(ValueError):
                adapter.validate(request)
        request = copy.deepcopy(self.request)
        request["authorization"]["allowCost"] = True
        with self.assertRaises(ValueError):
            adapter.validate(request)

    def test_fixture_protocol(self):
        binding = adapter.validate(self.request)
        # Separate local synthetic process; receives IDs only, never provider/private data.
        script = "import json,sys; v=json.load(sys.stdin); print(json.dumps(dict(v, reply='TEST ONLY: synthetic response', fixture=True)))"
        p = subprocess.run([sys.executable, "-I", "-B", "-c", script], input=json.dumps(binding),
                           text=True, capture_output=True, check=True, timeout=1)
        reply = json.loads(p.stdout)
        self.assertEqual(reply["requestID"], self.request["requestID"])
        self.assertEqual(reply["coordinatorID"], self.request["coordinatorID"])
        self.assertTrue(reply["fixture"])
        self.assertIn("TEST ONLY", reply["reply"])

    def test_fixture_timeout(self):
        with self.assertRaises(subprocess.TimeoutExpired):
            subprocess.run([sys.executable, "-I", "-B", "-c", "import time; time.sleep(2)"],
                           capture_output=True, timeout=0.1, check=True)

if __name__ == "__main__":
    unittest.main()
