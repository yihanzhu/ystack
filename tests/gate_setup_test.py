"""Tests scripts/gate-setup.sh with a fake gh that keeps the state of one repository.

tests/gate-setup.test.sh runs this file. The same file is also the fake gh.
"""

import concurrent.futures
import copy
import json
import os
import subprocess
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SETUP = os.path.join(ROOT, "scripts/gate-setup.sh")
FILES = ["gate/gate.py", "gate/review.md", "gate/review.schema.json",
         "workflows/ci.yml", "workflows/gate.yml", "workflows/owner.yml"]


def fake_gh(args):
    """Answers the calls that gate-setup.sh makes. It writes each change into state["did"]."""
    path = os.environ["FAKE_STATE"]
    with open(path, encoding="utf-8") as f:
        s = json.load(f)

    def finish(answer=None, code=0):
        with open(path, "w", encoding="utf-8") as f:
            json.dump(s, f)
        text = json.dumps(answer)
        if code == 0 and jq is not None:
            text = subprocess.run(["jq", "-r", jq], input=text, stdout=subprocess.PIPE, text=True, check=True).stdout
        if answer is not None and not silent:
            print(text, end="")
        sys.exit(code)

    def change(what):
        if s.get("stop_after") is not None and len(s["did"]) >= s["stop_after"]:
            finish({"message": "stopped"}, 1)
        s["did"].append(what)

    jq, silent, method, fields, url = None, False, "GET", {}, None
    if args[0] == "secret":
        name, env = args[2], args[args.index("--env") + 1]
        change(f"secret {env}")
        value = sys.stdin.read()
        s["envs"][env]["secrets"][name] = value if name == "CLAUDE_CODE_OAUTH_TOKEN" else len(value)
        finish()
    rest = iter(args[1:])
    for a in rest:
        if a in ("-H", "--input"):
            next(rest)
        elif a == "--jq":
            jq = next(rest)
        elif a == "--method":
            method = next(rest)
        elif a in ("-f", "-F"):
            key, _, value = next(rest).partition("=")
            fields[key] = value
        elif a == "--silent":
            silent = True
        elif a != "--paginate":
            url = a
    if "--input" in args:
        fields = json.load(sys.stdin)
    url, _, query = url.partition("?")
    s["calls"].append(f"{method} {url}")
    if s.get("fail") == f"{method} {url}":
        finish({"message": "Server Error"}, 1)
    if url.startswith("users/"):
        finish({"id": 7})
    if not url.lower().startswith("repos/o/new"):
        finish({"message": "Not Found"}, 1)
    url = url[len("repos/o/new"):].strip("/")
    if method != "GET":
        change(f"{method} {url}")
    part = url.split("/")

    def items(kept, field="id"):
        if method == "GET":
            finish(kept)
        if method == "POST":
            s["next"] += 1
            kept.append({**fields, field: s["next"]})
        elif method == "PUT":
            next(k for k in kept if k["id"] == int(part[-1])).update(fields)
        elif method == "DELETE":
            kept[:] = [k for k in kept if k["id"] != int(part[-1])]
        finish({})

    if url == "":
        finish({"full_name": "o/new", "visibility": s["visibility"], "default_branch": "main"})
    if part[0] == "contents":
        name = "/".join(part[1:])
        if name == ".github/workflows":
            finish([{"name": f.rsplit("/", 1)[1]} for f in s["files"] if f.startswith(name)])
        finish(*([{"sha": s["files"][name], "type": "file"}] if name in s["files"] else [{"message": "Not Found"}, 1]))
    if part[0] == "rulesets":
        if method == "GET" and len(part) == 2:
            finish({**next(r for r in s["rulesets"] if r["id"] == int(part[1])), "created_at": "2026-01-02T03:04:05.678Z"})
        items(s["rulesets"])
    if part[0] == "keys":
        fields = {**fields, "read_only": fields.get("read_only") != "false"} if method == "POST" else fields
        items(s["keys"])
    if url == "actions/permissions/workflow":
        s["token"] = [fields["default_workflow_permissions"], False] if method == "PUT" else s["token"]
        finish({"default_workflow_permissions": s["token"][0], "can_approve_pull_request_reviews": s["token"][1]})
    if url == "actions/secrets":
        finish({"total_count": 0})
    if part[:2] == ["actions", "runs"]:
        if method == "GET":
            runs = [r for r in s["runs"] if "created=" not in query or r["old"]]
            finish({"total_count": len(runs), "workflow_runs": runs})
        run = next(r for r in s["runs"] if r["id"] == int(part[2]))
        if part[-1] == "cancel" and run["status"] != "stubborn":
            run["status"] = "completed"
        elif method == "DELETE" and run["status"] == "completed":
            s["runs"].remove(run)
        finish({})
    if part[0] == "git":
        finish([{"ref": "refs/heads/gate-log"}] if s["log"] else [])
    if part[0] == "environments":
        if method == "PUT":
            env = s["envs"].setdefault(part[1], {"policies": [], "secrets": {}})
            env["policy"], env["reviewers"] = fields["deployment_branch_policy"], fields["reviewers"] or []
            finish({})
        if part[1] not in s["envs"]:
            finish({"message": "Not Found"}, 1)
        env = s["envs"][part[1]]
        if len(part) == 2:
            finish({"deployment_branch_policy": env["policy"], "protection_rules": [
                {"type": "branch_policy"}, {"type": "required_reviewers", "reviewers": [
                    {"reviewer": {"login": "o", "id": r["id"]}} for r in env["reviewers"]]}]})
        if part[2] == "secrets":
            finish({"secrets": [{"name": n} for n in env["secrets"]]})
        if method == "GET":
            finish({"branch_policies": env["policies"]})
        items(env["policies"])
    raise SystemExit(f"fake gh: no answer for {method} {url}")


class SetupTest(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.dir = scratch.name
        os.mkdir(self.dir + "/bin")
        with open(self.dir + "/bin/gh", "w", encoding="utf-8") as f:
            f.write(f'#!/bin/bash\nexec python3 -I "{os.path.abspath(__file__)}" gh "$@"\n')
        with open(self.dir + "/bin/claude", "w", encoding="utf-8") as f:
            f.write('#!/bin/bash\n[ "$CLAUDE_CODE_OAUTH_TOKEN" = "$(printf %s good-token)" ] && [ "$(cat)" ] && exit 0\n'
                    'echo "401 invalid"; exit 1\n')
        for name in ("gh", "claude"):
            os.chmod(f"{self.dir}/bin/{name}", 0o755)
        files = {f".github/{f}": self.sh("git", "hash-object", f"{ROOT}/template/.github/{f}").strip() for f in FILES}
        self.state = {"visibility": "public", "files": {**files, ".github/ci.sh": "a", "SPEC.md": "b"},
                      "rulesets": [], "keys": [], "envs": {}, "token": ["write", True], "log": False,
                      "runs": [{"id": 3, "status": "in_progress", "old": True},
                               {"id": 2, "status": "completed", "old": True}],
                      "did": [], "calls": [], "next": 100}

    def sh(self, *args):
        return subprocess.run(args, stdout=subprocess.PIPE, text=True, check=True).stdout

    def call(self, state, *args, repo="o/new", token="good-\n  token\n\n"):
        """Runs the script on a copy of the state. It returns the exit code, the text and the new state."""
        with tempfile.TemporaryDirectory(dir=self.dir) as folder:
            path = folder + "/state.json"
            with open(path, "w", encoding="utf-8") as f:
                json.dump({**state, "did": [], "calls": []}, f)
            done = subprocess.run(["/bin/bash", SETUP, *args, repo], input=token, text=True, check=False,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                  env={**os.environ, "PATH": f"{self.dir}/bin:{os.environ['PATH']}",
                                       "FAKE_STATE": path, "GATE_SETUP_WAIT": "0"})
            with open(path, encoding="utf-8") as f:
                return done.returncode, done.stdout, json.load(f)

    def run_setup(self, *args, **options):
        code, self.text, self.state = self.call(self.state, *args, **options)
        return code

    def each(self, check, cases):
        """Runs the slow cases four at a time. Each has its own state."""
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            for case, problem in zip(cases, pool.map(check, cases)):
                with self.subTest(case=case):
                    self.assertIsNone(problem)

    def secrets(self):
        return sorted(name for name, env in self.state["envs"].items() if env["secrets"])

    def stops(self, why, *, changes):
        self.assertEqual(self.run_setup(), 1, self.text)
        self.assertRegex(self.text, why)
        self.assertEqual(self.secrets(), [])
        self.assertEqual(bool(self.state["did"]), changes)

    def test_install_check_and_install_again(self):
        self.assertEqual(self.run_setup("--check"), 1)
        self.assertEqual(self.state["did"], [])
        for _ in range(2):
            self.assertEqual(self.run_setup(), 0, self.text)
            self.assertEqual(self.secrets(), ["gate-land", "gate-owner", "gate-review"])
            self.assertEqual([k["read_only"] for k in self.state["keys"]], [False])
            did = self.state["did"]
            first_secret = next(i for i, d in enumerate(did) if d.startswith(("secret", "POST keys")))
            self.assertFalse([d for d in did[first_secret:] if not d.startswith(("secret", "POST keys"))])
            self.assertEqual(self.run_setup("--check"), 0, self.text)
            self.assertEqual(self.state["did"], [])

    def test_a_token_that_does_not_work_changes_nothing(self):
        for token, why in (("good-\n\ntoken\n", "401 invalid"), ("\n", "no token"), ("", "no token")):
            with self.subTest(token=token):
                self.assertEqual(self.run_setup(token=token), 1)
                self.assertIn(why, self.text)
                self.assertEqual(self.state["did"], [])

    def test_a_new_token_changes_only_the_token(self):
        self.assertEqual(self.run_setup(), 0, self.text)
        self.assertEqual(self.state["envs"]["gate-review"]["secrets"], {"CLAUDE_CODE_OAUTH_TOKEN": "good-token"})
        self.assertEqual(self.run_setup("--token", token="bad\n\n"), 1)
        self.assertEqual(self.state["did"], [])
        self.assertEqual(self.run_setup("--token"), 0, self.text)
        self.assertEqual(self.state["did"], ["secret gate-review"])
        self.assertNotIn("good-", self.text)

    def test_old_runs_are_gone_before_the_key_exists(self):
        self.assertEqual(self.run_setup(), 0, self.text)
        self.assertEqual(self.state["runs"], [])
        self.assertLess(self.state["did"].index("DELETE actions/runs/3"), self.state["did"].index("POST keys"))
        self.state["runs"] = [{"id": 9, "status": "completed", "old": True}]
        self.assertEqual(self.run_setup("--check"), 1)
        self.assertIn("BAD  no workflow run is older than the lock", self.text)

    def test_a_run_that_stays_stops_the_script(self):
        self.state["runs"][0]["status"] = "stubborn"
        self.stops("old workflow runs do not go away", changes=True)

    def test_a_wrong_main_stops_before_any_change(self):
        good = dict(self.state["files"])
        for files in ({**good, ".github/workflows/evil.yml": "x"}, {**good, ".github/gate/gate.py": "x"},
                      {k: v for k, v in good.items() if k != "SPEC.md"},
                      {k: v for k, v in good.items() if k != ".github/gate/review.md"}):
            with self.subTest(files=set(files) ^ set(good)):
                self.state["files"] = files
                self.stops("nothing changed", changes=False)
        self.state.update(files=good, visibility="private")
        self.stops("nothing changed", changes=False)

    def test_a_log_that_the_gate_did_not_make(self):
        self.state["log"] = True
        for _ in range(2):
            self.stops("somebody else made the branch gate-log", changes=True)
        self.state["log"] = False
        self.assertEqual(self.run_setup(), 0, self.text)
        self.state["log"] = True
        self.assertEqual(self.run_setup(), 0, self.text)

    def test_old_keys_and_policies_go(self):
        self.state["keys"] = [{"id": n, "read_only": n == 5} for n in range(1, 10)]
        self.state["envs"]["gate-land"] = {
            "policy": {"protected_branches": False, "custom_branch_policies": True}, "reviewers": [], "secrets": {},
            "policies": [{"id": 1, "name": "main", "type": "tag"}, {"id": 2, "name": "*", "type": "branch"}]}
        self.assertEqual(self.run_setup(), 0, self.text)
        self.assertEqual([k["id"] for k in self.state["keys"] if k["read_only"]], [5])
        self.assertEqual(len(self.state["keys"]), 2)
        policies = self.state["envs"]["gate-land"]["policies"]
        self.assertEqual([(p["type"], p["name"]) for p in policies], [("branch", "main")])

    def test_the_name_can_have_another_case(self):
        self.assertEqual(self.run_setup(repo="O/New"), 0, self.text)

    def test_a_failed_read_is_never_ok(self):
        self.assertEqual(self.run_setup(), 0, self.text)
        self.assertEqual(self.run_setup("--check"), 0, self.text)
        state = self.state

        def check(call):
            code, text, _ = self.call({**state, "fail": call}, "--check")
            return None if code == 1 else text
        self.each(check, sorted(set(state["calls"])))

    def test_a_stop_in_the_middle_can_be_repaired(self):
        self.state["keys"] = [{"id": 1, "read_only": False}]
        clean = copy.deepcopy(self.state)
        self.assertEqual(self.run_setup(), 0, self.text)
        # Stops before the last change of each kind, such as "POST rulesets" or "secret gate-owner".
        did = self.state["did"]
        stops = {" ".join([d.split()[0], d.split()[1].split("/")[0]]): i for i, d in enumerate(did)}
        self.assertGreater(len(stops), 9)

        def check(stop):
            code, text, state = self.call({**clean, "stop_after": stop})
            if code == 0:
                return "it did not stop"
            code, text, state = self.call({**state, "stop_after": None})
            keys = sum(not k["read_only"] for k in state["keys"])
            return None if (code, keys) == (0, 1) else text
        self.each(check, list(stops.values()))


if __name__ == "__main__":
    if sys.argv[1] == "gh":
        fake_gh(sys.argv[2:])
    part, parts = int(sys.argv[1]), int(sys.argv[2])
    names = [f"SetupTest.{name}" for name in unittest.defaultTestLoader.getTestCaseNames(SetupTest)]
    unittest.main(argv=[sys.argv[0], *names[part::parts]])
