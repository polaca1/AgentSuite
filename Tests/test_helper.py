"""Integration test using a strictly isolated synthetic local mailbox."""
import json, pathlib, subprocess, sys, tempfile, unittest, uuid
HELPER = pathlib.Path(__file__).resolve().parents[1] / "skills/agent-suite/scripts/agent_suite.py"
class HelperTests(unittest.TestCase):
    def test_cooperative_message_path(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp) / "store"
            def invoke(command, *args):
                run = subprocess.run([sys.executable, "-B", str(HELPER), "--root", str(root), command,
                                      "--project", "ExampleProject", *args], check=True, capture_output=True, text=True)
                return json.loads(run.stdout)
            def register(role):
                return invoke("register", "--project-name", "SYNTHETIC TEST", "--name", role, "--provider", "unknown",
                              "--model", "unknown", "--role", role, "--task", "TEST ONLY", "--detail", "TEST ONLY")["id"]
            c, a = register("coordinator"), register("worker")
            question = str(uuid.uuid4())
            folder = root / "projects" / "ExampleProject" / "messages" / a
            folder.mkdir(parents=True, exist_ok=True)
            data = {"id":question, "projectID":"ExampleProject", "agentID":a, "author":"user",
                    "body":"SYNTHETIC TEST", "createdAt":"2025-01-01T12:00:00Z", "coordinatorID":c}
            (folder / (question + ".json")).write_text(json.dumps(data))
            self.assertEqual(invoke("inbox", "--agent", a), [])
            self.assertEqual(len(invoke("coordinator-inbox", "--agent", c)), 1)
            invoke("forward", "--agent", c, "--target", a, "--message", question)
            self.assertEqual(len(invoke("inbox", "--agent", a)), 1)
            reply = invoke("reply", "--agent", a, "--message", question, "--text", "TEST ONLY reply")
            self.assertEqual(reply["replyTo"], question)
            invoke("relay", "--agent", c, "--target", a, "--message", question)
            self.assertTrue((root/"projects"/"ExampleProject"/"relay"/a/(question+".json")).is_file())

if __name__ == "__main__":
    unittest.main()
