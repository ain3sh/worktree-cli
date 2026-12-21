"""Exercise the shipped CLI with real Git worktrees and isolated task runners."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
CLI = Path(os.environ.get("WORKTREE_CLI_TEST_BINARY", ROOT / "worktree-cli"))
SETUP = 'test -f .ready && test -f carried && echo setup >> "$TEST_EVENTS" && touch artifact'


class SetupJourney(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="worktree setup ")
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.repo = self.base / "repo"
        self.events = self.base / "events"
        self.bin = self.base / "bin"
        self.bin.mkdir()
        home = self.base / "home"
        scripts = home / ".agents/skills/worktree-setup/scripts"
        scripts.mkdir(parents=True)
        global_config = home / ".gitconfig"
        global_config.touch(mode=0o600)
        self.env = {
            **os.environ, "HOME": str(home), "XDG_CONFIG_HOME": str(home / ".config"),
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": str(global_config),
            "PATH": f"{self.bin}:{os.environ['PATH']}", "TEST_EVENTS": str(self.events),
        }
        subprocess.run(["git", "clone", "--quiet", "--shared", str(ROOT), str(self.repo)],
                       env=self.env, check=True)
        self.git("checkout", "--quiet", "-B", "fixture-base")
        self.git("config", "gtr.worktrees.dir", str(self.base / "worktrees"))
        (self.repo / "carried").write_text("dirty carryover")
        (scripts / "repair.py").write_text(
            'import os\nfrom pathlib import Path\n'
            'assert Path("carried").is_file()\n'
            'Path(".ready").touch()\n'
            'with open(os.environ["TEST_EVENTS"], "a") as f: f.write("repair\\n")\n')
        (scripts / "verify.py").write_text(
            'import os\nfrom pathlib import Path\n'
            'assert Path(".ready").exists()\n'
            'if os.environ.get("EXPECT_ARTIFACT"): assert Path("artifact").exists()\n'
            'with open(os.environ["TEST_EVENTS"], "a") as f: f.write("verify\\n")\n')
        # uv is a process boundary; execute the actual embedded Python and the
        # fixture repair/verify scripts without depending on installed skills.
        self.executable("uv", '#!/usr/bin/env bash\nshift 3\nexec python3 "$@"\n')
        runner = '''#!/usr/bin/env python3
import json, os
from pathlib import Path
import subprocess, sys
name = Path(sys.argv[0]).name
args = sys.argv[1:]
assert "install" not in args, args
with open(os.environ["TEST_EVENTS"], "a") as f:
    f.write(name + ":" + " ".join(args) + "\\n")
if name == "just":
    command = Path(args[1]).read_text().splitlines()[1].strip()
else:
    assert args == ["run", "setup"], args
    command = json.loads(Path("package.json").read_text())["scripts"]["setup"]
sys.exit(subprocess.run(["bash", "-ec", command]).returncode)
'''
        for name in ("npm", "pnpm", "yarn", "bun", "just"):
            self.executable(name, runner)

    def executable(self, name, body):
        path = self.bin / name
        path.write_text(body)
        path.chmod(0o755)

    def git(self, *args):
        return subprocess.run(["git", "-C", str(self.repo), *args],
                              env=self.env, check=True, capture_output=True, text=True)

    def package(self, manager="npm", script=SETUP):
        (self.repo / "package.json").write_text(json.dumps({
            "packageManager": f"{manager}@1.0.0", "scripts": {"setup": script},
        }))

    def cli(self, *args, cwd=None):
        return subprocess.run([str(CLI), *args],
                              cwd=cwd or self.repo, env=self.env, capture_output=True, text=True)

    def new(self, *args, cwd=None):
        return self.cli("new", "feature", "--from-current", "--no-fetch", "--yes", *args, cwd=cwd)

    def trace(self):
        return self.events.read_text().splitlines() if self.events.exists() else []

    def test_package_managers_and_porcelain(self):
        for manager in ("npm", "pnpm", "yarn", "bun"):
            with self.subTest(manager=manager):
                self.package(manager)
                (self.repo / "package-lock.json").write_text("{}")
                (self.repo / "yarn.lock").touch()
                self.env["EXPECT_ARTIFACT"] = "1"
                result = self.cli("new", manager, "--from-current", "--no-fetch", "--porcelain")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual([line.split("\t")[0] for line in result.stdout.splitlines()],
                                 ["path", "branch", "hook_status"])
                self.assertEqual(self.trace()[-4:], ["repair", f"{manager}:run setup", "setup", "verify"])

    def test_porcelain_reports_dispatched_hook_and_disabled_hook(self):
        self.package(script="exit 99")
        self.git("config", "gtr.hook.postCreate", 'echo hook >> "$TEST_EVENTS"')
        result = self.new("--porcelain")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("hook_status\tran", result.stdout.splitlines())
        self.assertEqual(self.trace(), ["repair", "hook", "verify"])
        result = self.cli("new", "without-hooks", "--from-current", "--no-fetch",
                          "--no-hooks", "--porcelain")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("hook_status\tdisabled", result.stdout.splitlines())
        self.assertEqual(self.trace(), ["repair", "hook", "verify", "repair", "verify"])

    def test_lockfile_selection_and_ambiguity(self):
        (self.repo / "package.json").write_text(json.dumps({"scripts": {"setup": SETUP}}))
        lock = self.repo / "pnpm-lock.yaml"
        lock.touch()
        result = self.cli("new", "lockfile", "--from-current", "--no-fetch", "--yes")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.trace()[-4:], ["repair", "pnpm:run setup", "setup", "verify"])
        (self.repo / "yarn.lock").touch()
        result = self.new()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Multiple package-manager lockfiles", result.stderr)
        lock.unlink()
        (self.repo / "yarn.lock").unlink()
        (self.repo / "Makefile").write_text("setup:\n\texit 99\n")
        result = self.cli("new", "ambiguous", "--from-current", "--no-fetch", "--yes")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Multiple declared setup tasks", result.stderr)
        self.git("config", "gtr.hook.postCreate", SETUP)
        result = self.cli("new", "chosen", "--from-current", "--no-fetch", "--yes")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.trace()[-3:], ["repair", "setup", "verify"])

    def test_language_neutral_runners(self):
        for runner, file in (("make", "Makefile"), ("just", "justfile")):
            with self.subTest(runner=runner):
                path = self.repo / file
                path.write_text(f"setup:\n\t{SETUP.replace('$TEST_EVENTS', '$$TEST_EVENTS') if runner == 'make' else SETUP}\n")
                result = self.cli("new", runner, "--from-current", "--no-fetch", "--yes")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.trace()[-1], "verify")
                self.assertTrue((self.base / "worktrees" / runner / "artifact").exists())
                path.unlink()

    def test_explicit_hooks_override_and_run_after_repair(self):
        self.package(script="exit 99")
        self.git("config", "gtr.hook.postCreate", SETUP)
        self.env["EXPECT_ARTIFACT"] = "1"
        result = self.new()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.trace(), ["repair", "setup", "verify"])
        self.events.write_text("")
        result = self.cli("new", "skip-setup", "--from-current", "--no-fetch", "--no-setup")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("repair", self.trace())

    def test_skip_flags_and_no_task(self):
        cases = (("no-setup", ["--no-setup"], []),
                 ("no-hooks", ["--no-hooks"], ["repair", "verify"]),
                 ("plain", [], ["repair", "verify"]))
        for branch, flags, expected in cases:
            with self.subTest(branch=branch):
                if branch != "plain":
                    self.package(script="exit 99")
                else:
                    (self.repo / "package.json").unlink()
                self.events.write_text("")
                result = self.cli("new", branch, "--from-current", "--no-fetch", "--yes", *flags)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.trace(), expected)

    def test_failure_keeps_worktree_and_setup_can_retry(self):
        self.package(script="exit 17")
        result = self.new("--porcelain")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "")
        target = self.base / "worktrees/feature"
        self.assertTrue(target.is_dir())
        self.assertNotIn("verify", self.trace())
        (target / "package.json").write_text(json.dumps({"scripts": {"setup": SETUP}}))
        self.env["EXPECT_ARTIFACT"] = "1"
        subdir = target / "subdir"
        subdir.mkdir()
        result = self.cli("setup", "--from", str(self.repo), cwd=subdir)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.trace()[-4:], ["repair", "npm:run setup", "setup", "verify"])

    def test_untrusted_hook_does_not_trigger_guessed_setup(self):
        self.package(script="exit 99")
        (self.repo / ".gtrconfig").write_text('[hooks]\npostCreate = "exit 98"\n')
        result = self.new()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Untrusted", result.stderr)
        self.assertEqual(self.trace(), ["repair", "verify"])

    def test_creation_from_subdirectory_and_editor_order(self):
        self.package()
        subdir = self.repo / "subdir"
        subdir.mkdir()
        (subdir / "dirty").touch()
        self.executable("editor-probe", '#!/usr/bin/env bash\necho editor >> "$TEST_EVENTS"\n')
        self.git("config", "gtr.editor.default", "editor-probe")
        result = self.new("--editor", cwd=subdir)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.trace(), ["repair", "npm:run setup", "setup", "verify", "editor"])
        self.assertTrue((self.base / "worktrees/feature/subdir/dirty").exists())


if __name__ == "__main__":
    unittest.main()
