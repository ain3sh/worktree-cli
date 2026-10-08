"""Run the workflow's real metadata shell against deterministic HTTP failures."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import unittest


ROOT = Path(__file__).resolve().parents[1]


class ReleaseMetadata(unittest.TestCase):
    def run_metadata(self, statuses, event="schedule", ref="refs/heads/main"):
        workflow = (ROOT / ".github/workflows/release.yml").read_text()
        step = workflow.split("      - name: Determine release metadata\n", 1)[1]
        step = step.split("      - name: Build standalone executable\n", 1)[0]
        script = "\n".join(line[10:] for line in step.split("        run: |\n", 1)[1].splitlines())
        for key, value in {"github.event_name": event, "inputs.version": "",
                           "inputs.create_release": "", "github.ref": ref,
                           "github.ref_name": ref.rsplit("/", 1)[-1]}.items():
            script = script.replace("${{ " + key + " }}", value)
        requests = []

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                requests.append(self.headers.get("Authorization"))
                status = statuses[min(len(requests) - 1, len(statuses) - 1)]
                if requests[-1] != "Bearer fixture-token":
                    status = 403
                self.send_response(status)
                self.end_headers()
                self.wfile.write(b'{"tag_name":"v2.11.1"}' if status == 200 else b"HTTP failure")

            def log_message(self, *args):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            script = script.replace("https://api.github.com/repos/coderabbitai/git-worktree-runner/releases/latest",
                                    f"http://127.0.0.1:{server.server_port}/latest")
            # Isolate Git remote/tag operations, not the HTTP client or parsing.
            script = 'git() { [ "$1" = fetch ]; }\n' + script
            with tempfile.TemporaryDirectory() as temp:
                output = Path(temp) / "output"
                result = subprocess.run(["bash", "-e", "-c", script], cwd=ROOT,
                                        env={**os.environ, "GH_TOKEN": "fixture-token",
                                             "GITHUB_OUTPUT": str(output)},
                                        capture_output=True, text=True, timeout=20)
                values = output.read_text() if output.exists() else ""
            return result, values, requests
        finally:
            server.shutdown()
            server.server_close()
            thread.join()

    def test_authenticated_lookup_retries_transient_failure(self):
        result, values, requests = self.run_metadata([504, 200])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(requests, ["Bearer fixture-token", "Bearer fixture-token"])
        self.assertIn("version=2.11.1\n", values)
        self.assertIn("should_release=true\n", values)

    def test_http_failure_stops_before_json_parsing(self):
        result, values, requests = self.run_metadata([403])
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(requests, ["Bearer fixture-token"])
        self.assertEqual(values, "")
        self.assertNotIn("JSONDecodeError", result.stderr)

    def test_tag_release_does_not_depend_on_upstream_api(self):
        result, values, requests = self.run_metadata([403], "push", "refs/tags/v2.13.0")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(requests, [])
        self.assertIn("version=2.13.0\n", values)
        self.assertIn("should_release=true\n", values)


if __name__ == "__main__":
    unittest.main()
