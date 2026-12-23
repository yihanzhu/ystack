"""Tests scripts/gate-setup.sh with a fake gh that keeps the state of one repository.

tests/gate.test.sh runs this file. The fake gh sends each call to this process, because
one Python for each of the many calls takes minutes.
"""

import base64
import concurrent.futures
import copy
import json
import os
import socketserver
import subprocess
import sys
import tempfile
import threading
import unittest

sys.dont_write_bytecode = True
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SETUP = os.path.join(ROOT, "scripts/gate-setup.sh")
FILES = ["gate/gate.py", "gate/review.md", "gate/review.schema.json",
         "workflows/ci.yml", "workflows/gate.yml", "workflows/owner.yml"]


FAKE_GH = """#!/bin/bash
data=
case " $* " in *" --input "* | " secret "*) data=$(cat) ;; esac
exec 3<> "/dev/tcp/127.0.0.1/$FAKE_PORT"
printf '%s\\0' "$#" "$FAKE_STATE" "$GH_HOST $GH_TOKEN" "$@" "$data" >&3
read -r code <&3
cat <&3
exit "$code"
"""


# The owner adds the key on the website. In the tests that happens as soon as the key exists.
FAKE_KEYGEN = """#!/bin/bash
PATH=${PATH#*:} ssh-keygen "$@" && "${0%/*}/gh" owner-adds "$(cut -d ' ' -f 1,2 "${@: -1}.pub")"
exit 0
"""


class Done(Exception):
    """The fake gh ends with this exit code and this text."""


class Server(socketserver.StreamRequestHandler):
    states = {}

    def handle(self):
        def field():
            text = b""
            while not text.endswith(b"\0"):
                text += self.rfile.read(1)
            return text[:-1].decode()
        count = int(field())
        state, login, *args = [field() for _ in range(count + 2)]
        try:
            fake_gh(self.states[state], args, field(), login)
        except Done as e:
            self.wfile.write(f"{e.args[0]}\n{e.args[1]}".encode())


def fake_gh(s, args, data, login):
    """Answers the calls that gate-setup.sh makes. It writes each change into state["did"]."""
    def finish(answer=None, code=0):
        text = json.dumps(answer)
        if code == 0 and jq is not None:
            text = subprocess.run(["jq", "-r", jq], input=text, stdout=subprocess.PIPE, text=True, check=True).stdout
        raise Done(code, "" if answer is None or silent else text)

    def change(what):
        if s.get("stop_after") is not None and len(s["did"]) >= s["stop_after"]:
            finish({"message": "stopped"}, 1)
        s["did"].append(what)

    def now():
        s["next"] += 1
        return f"2026-01-01T{s['next'] // 3600:02}:{s['next'] // 60 % 60:02}:{s['next'] % 60:02}Z"

    jq, silent, method, fields, url = None, False, "GET", {}, None
    if args[0] == "secret":
        name, env = args[2], args[args.index("--env") + 1]
        change(f"secret {env}")
        value = data
        assert value.strip()
        # For the key, it keeps which deploy key the secret belongs to.
        s["envs"][env]["secrets"][name] = value if name != "GATE_KEY" else s["keys"][-1]["id"]
        s["envs"][env].setdefault("times", {})[name] = now()
        if s["owner"] == "runs it twice" and env == "gate-review":
            s["keys"] = [{**s["keys"][-1], "key": "the key of the other run"}]
        finish()
    if args[0] == "owner-adds":
        if s["owner"] == "forgets":
            finish()
        change("POST keys")
        s["next"] += 1
        s["keys"].append({"id": s["next"], "key": args[1] + "x" * (s["owner"] == "another"),
                          "read_only": s["owner"] == "read-only", "created_at": now()})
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
        fields = json.loads(data)
    url, _, query = url.partition("?")
    s["calls"].append(f"{method} {url}")
    if s.get("fail") == f"{method} {url}":
        finish({"message": "Server Error"}, 1)
    if url.startswith("users/"):
        finish({"id": 7})
    if url == "graphql":
        finish({"data": {"repository": {"branchProtectionRules": {"totalCount": s["old_protection"]}}}})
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
            kept.append({**fields, field: s["next"], "created_at": now()})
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
        text = base64.encodebytes((s["spec"] if name == "SPEC.md" else "x").encode()).decode()
        finish(*([{"sha": s["files"][name], "type": "file", "content": text}] if name in s["files"] else [{"message": "Not Found"}, 1]))
    if part[0] == "rulesets":
        if method == "GET" and len(part) == 2:
            finish({**next(r for r in s["rulesets"] if r["id"] == int(part[1])), "created_at": "2026-01-02T03:04:05.678Z"})
        items(s["rulesets"])
    if part[0] == "rules":
        finish([{"type": rule["type"], "ruleset_id": r["id"]} for r in s["rulesets"] for rule in r["rules"]])
    if url.startswith("actions/permissions") and login != "github.com github_pat_one-day" and not s.get("admin", True):
        finish({"message": "Resource not accessible by personal access token"}, 1)
    if url == "actions/permissions":
        finish({"enabled": s["actions"][0], "allowed_actions": s["actions"][1]})
    if url == "actions/permissions/selected-actions":
        finish({"github_owned_allowed": s["github_owned"]})
    if part[:2] == ["actions", "workflows"]:
        if part[-1] == "enable":
            s["workflows"][part[2]] = "active"
        finish({"state": s["workflows"][part[2]]})
    if part[0] == "keys":
        fields = {**fields, "read_only": fields.get("read_only") != "false"} if method == "POST" else fields
        items(s["keys"])
    if url == "actions/permissions/workflow":
        s["token"] = [fields["default_workflow_permissions"], False] if method == "PUT" else s["token"]
        finish({"default_workflow_permissions": s["token"][0], "can_approve_pull_request_reviews": s["token"][1]})
    if url == "actions/secrets":
        finish({"total_count": s["open_secrets"]})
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
    if url == "environments":
        finish({"environments": [{"name": n} for n in ("Production", *s["envs"])]})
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
                {"type": "branch_policy"}, *env.get("more_rules", []), *([{"type": "required_reviewers", "reviewers": [
                    {"reviewer": {"login": "o", "id": r["id"]}} for r in env["reviewers"]]}] if env["reviewers"] else [])]})
        if part[2] == "secrets" and len(part) == 4:
            finish(*([{"updated_at": env["times"][part[3]]}] if part[3] in env["secrets"] else [{"message": "Not Found"}, 1]))
        if part[2] == "secrets":
            finish({"secrets": [{"name": n} for n in env["secrets"]]})
        if method == "GET":
            finish({"branch_policies": env["policies"]})
        items(env["policies"])
    raise AssertionError(f"fake gh: no answer for {method} {url}")


class SetupTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        server = socketserver.ThreadingTCPServer(("127.0.0.1", 0), Server)
        cls.port = server.server_address[1]
        threading.Thread(target=server.serve_forever, daemon=True).start()
        cls.addClassCleanup(server.server_close)
        cls.addClassCleanup(server.shutdown)

    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.dir = scratch.name
        os.mkdir(self.dir + "/bin")
        with open(self.dir + "/bin/gh", "w", encoding="utf-8") as f:
            f.write(FAKE_GH)
        with open(self.dir + "/bin/claude", "w", encoding="utf-8") as f:
            f.write('#!/bin/bash\n[ "$CLAUDE_CODE_OAUTH_TOKEN" = "$(printf %s sk-ant-good-token)" ] && [ "$(cat)" ] && exit 0\n'
                    '[ "$CLAUDE_CODE_OAUTH_TOKEN" = sk-ant-old-program ] && echo "unknown option" >&2 && exit 1\n'
                    'echo "401 invalid"; exit 1\n')
        with open(self.dir + "/bin/ssh-keygen", "w", encoding="utf-8") as f:
            f.write(FAKE_KEYGEN)
        for name in ("gh", "claude", "ssh-keygen"):
            os.chmod(f"{self.dir}/bin/{name}", 0o755)
        files = {f".github/{f}": self.sh("git", "hash-object", f"{ROOT}/template/.github/{f}").strip() for f in FILES}
        self.state = {"visibility": "public", "files": {**files, ".github/ci.sh": "a", "SPEC.md": "b"},
                      "spec": "# Spec\n" + "Add numbers.\n" * 9 + "\nBudget: 30 PRs and 7 days.\n",
                      "rulesets": [], "keys": [], "owner": "adds", "envs": {}, "token": ["write", True], "log": False,
                      "runs": [{"id": 3, "status": "in_progress", "old": True},
                               {"id": 2, "status": "completed", "old": True}],
                      "workflows": {n: "active" for n in ("ci.yml", "gate.yml", "owner.yml")},
                      "actions": [True, "all"], "github_owned": True, "open_secrets": 0, "old_protection": 0,
                      "did": [], "calls": [], "next": 100}

    def sh(self, *args):
        return subprocess.run(args, stdout=subprocess.PIPE, text=True, check=True).stdout

    def call(self, state, *args, repo="o/new", token="sk-ant-good-\n  token\n\n"):
        """Runs the script on a copy of the state. It returns the exit code, the text and the new state."""
        state = {**copy.deepcopy(state), "did": [], "calls": []}
        name = str(id(state))
        Server.states[name] = state
        done = subprocess.run(["/bin/bash", SETUP, *args, repo], input=token, text=True, check=False,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              env={**os.environ, "PATH": f"{self.dir}/bin:{os.environ['PATH']}", "GH_TOKEN": "small",
                                   "GH_HOST": "github.example",
                                   "FAKE_PORT": str(self.port), "FAKE_STATE": name, "GATE_SETUP_WAIT": "0"})
        del Server.states[name]
        return done.returncode, done.stdout, state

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
        for token, why in (("sk-ant-good-\n\ntoken\n", "401 invalid"), ("sk-ant-old-program\n\n", "unknown option"),
                           ("github_pat_x\n\n", "this is another token"), ("\n", "no token"), ("", "no token")):
            with self.subTest(token=token):
                self.assertEqual(self.run_setup(token=token), 1)
                self.assertIn(why, self.text)
                self.assertEqual(self.state["did"], [])

    def test_a_new_token_changes_only_the_token(self):
        self.assertEqual(self.run_setup(), 0, self.text)
        self.assertEqual(self.state["envs"]["gate-review"]["secrets"], {"CLAUDE_CODE_OAUTH_TOKEN": "sk-ant-good-token"})
        self.assertEqual(self.run_setup("--token", token="sk-ant-bad\n\n"), 1)
        self.assertEqual(self.state["did"], [])
        self.assertEqual(self.run_setup("--token"), 0, self.text)
        self.assertEqual(self.state["did"], ["secret gate-review"])
        self.assertNotIn("good-", self.text)
        self.state["rulesets"][0]["enforcement"] = "disabled"
        self.assertEqual(self.run_setup("--token"), 1)
        self.assertEqual(self.state["did"], [])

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
        self.state["files"], spec = good, self.state["spec"]
        for text in ("No line.\n", spec + "Budget: 90 PRs and 9 days.\n", spec + "Budget: no limit\n", spec.replace("30", "0"), spec.replace("days.", "days. More")):
            with self.subTest(text=text):
                self.state["spec"] = text
                self.stops("SPEC.md has one line such as", changes=False)
        self.state["spec"] = spec
        self.state.update(visibility="private")
        self.stops("nothing changed", changes=False)

    def test_what_can_stop_the_gate_later_stops_the_setup_before_any_change(self):
        clean = copy.deepcopy(self.state)
        env = {"policy": {}, "reviewers": [], "policies": [], "secrets": {"DEPLOY": 1}}
        other = {"id": 1, "name": "reviews", "rules": [{"type": "pull_request"}]}
        for change, why in (({"actions": [False, None]}, "GitHub Actions is on"),
                            ({"actions": [True, "local_only"]}, "GitHub Actions is on"),
                            ({"actions": [True, "selected"], "github_owned": False}, "GitHub Actions is on"), ({"open_secrets": 1}, "open to all workflows"),
                            ({"old_protection": 1}, "older kind of protection"),
                            ({"rulesets": [other]}, r'main has no other rule: want .* got .\["pull_request"\]'),
                            ({"envs": {"gate-review": env}}, "gate-review holds no other secret")):
            with self.subTest(why=why):
                self.state = {**copy.deepcopy(clean), **change}
                self.assertEqual(self.run_setup(), 1)
                self.assertRegex(self.text, "BAD  .*" + why)
                self.assertIn("nothing changed", self.text)
                self.assertEqual(self.state["did"], [])

    def test_a_token_for_one_run_gives_the_admin_rights(self):
        self.state["admin"] = False
        for mode in ((), ("--check",), ("--token",)):
            for typed, why in (("\n", "no token"), ("github_pat_wrong\n\n", "this token cannot read the settings"),
                               ("sk-ant-x\n\n", "this is another token")):
                with self.subTest(mode=mode, why=why):
                    self.assertEqual(self.run_setup(*mode, token=typed), 1)
                    self.assertIn(why, self.text)
                    self.assertEqual(self.state["did"], [])
        self.assertEqual(self.run_setup(token="github_pat_one-\nday\n\nsk-ant-good-\n  token\n\n"), 0, self.text)
        self.assertEqual(self.run_setup("--check", token="github_pat_one-day\n\n"), 0, self.text)
        self.assertIn("&expires_in=1&administration=write", self.text)
        self.assertNotIn("one-day", self.text)

    def test_a_workflow_that_github_turned_off(self):
        self.assertEqual(self.run_setup(), 0, self.text)
        self.state["workflows"]["owner.yml"] = "disabled_manually"
        self.assertEqual(self.run_setup("--check"), 1)
        self.assertIn("BAD  the workflow owner.yml is on", self.text)
        self.assertEqual(self.run_setup(), 0, self.text)
        self.assertEqual(self.state["workflows"]["owner.yml"], "active")

    def test_an_environment_that_waits_or_that_a_branch_can_use(self):
        self.state["actions"] = [True, "selected"]
        self.assertEqual(self.run_setup(), 0, self.text)
        clean = copy.deepcopy(self.state)
        self.state["envs"]["gate-land"]["more_rules"] = [{"type": "wait_timer"}]
        self.assertEqual(self.run_setup("--check"), 1)
        self.assertIn("BAD  gate-land has no other rule that makes it wait", self.text)
        self.state = clean
        self.state["envs"]["gate-review"]["policies"].append({"id": 9, "name": "*", "type": "branch"})
        self.assertEqual(self.run_setup("--token"), 1)
        self.assertIn("nothing changed", self.text)
        self.assertEqual(self.state["did"], [])

    def test_a_log_that_the_gate_did_not_make(self):
        self.state["log"] = True
        for _ in range(2):
            self.stops("somebody else made the branch gate-log", changes=True)
        self.state["log"] = False
        self.assertEqual(self.run_setup(), 0, self.text)
        self.state["log"] = True
        self.assertEqual(self.run_setup(), 0, self.text)

    def test_the_secrets_wait_for_the_key_that_the_owner_adds(self):
        for owner in ("forgets", "read-only", "another"):
            self.state["owner"] = owner
            self.stops("the gate has no key", changes=True)
            self.state["keys"] = []
        self.state["owner"] = "runs it twice"
        self.assertEqual(self.run_setup(), 1)
        self.assertIn("BAD  the key is still the one that this run made", self.text)
        self.state["owner"] = "adds"
        self.assertEqual(self.run_setup(), 0, self.text)
        self.assertIn(self.state["keys"][0]["key"], self.text.split("\n"))
        self.assertIn("https://github.com/o/new/settings/keys/new", self.text)

    def test_old_keys_and_policies_go(self):
        self.state["keys"] = [{"id": n, "key": f"old {n}", "read_only": n == 5} for n in range(1, 10)]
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
        self.state["keys"] = [{"id": 1, "key": "old", "read_only": False}]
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

    def test_the_check_sees_a_second_setup_that_stopped(self):
        self.assertEqual(self.run_setup(), 0, self.text)
        first = copy.deepcopy(self.state)
        self.assertEqual(self.run_setup(), 0, self.text)
        did = self.state["did"]
        stops = [did.index(d) for d in ("POST keys", "secret gate-land", "secret gate-owner", "secret gate-review")]

        def check(stop):
            code, text, state = self.call({**first, "stop_after": stop})
            if code == 0:
                return "it did not stop"
            code, text, _ = self.call({**state, "stop_after": None}, "--check")
            mine = {state["envs"][n]["secrets"]["GATE_KEY"] for n in ("gate-land", "gate-owner")}
            works = mine == {k["id"] for k in state["keys"] if not k["read_only"]}
            return None if (code == 0) == works else text
        self.each(check, stops)


if __name__ == "__main__":
    part, parts = int(sys.argv[1]), int(sys.argv[2])
    names = [f"SetupTest.{name}" for name in unittest.defaultTestLoader.getTestCaseNames(SetupTest)]
    unittest.main(argv=[sys.argv[0], *names[part::parts]])
