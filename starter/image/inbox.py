#!/usr/bin/env python3
"""Task inbox for one Claude Code actor: an HTTP server that runs one task at a time.

It is reached only through `kubectl ate proxy actor` (Substrate's router); the pod network does
not expose the port. Tasks are spooled to disk under /work, so a suspend, a resume or a crash
never loses the queue. One worker thread runs the tasks in order.

For each task it makes a fresh clone of the repository on a new branch, runs `claude -p` in it
with the pull request instructions below, and stores the result. A task may call the `ask`
helper (ask.py), which waits for a person's answer on the pull request. The actor can be
suspended while it waits; after a resume the same claude process goes on.

Token: prefer INBOX_TOKEN_FILE (a file with the token, 32+ characters, mounted when the actor is
created; INBOX_ACTOR names the actor, default "actor"). Then nobody can claim the inbox, since
the token is fixed before the port opens. Without it the first claim wins (trust on first use),
so `starter-agent new` claims at once, before anything else can reach the actor.

There is no isolation between tasks on one actor: the home directory and /work are kept. For
input you do not trust, use a fresh actor per task.

Protocol (JSON over HTTP):
  POST /claim  {"actor": name, "token": t}  fallback when no token was provisioned: the first
                                            claim sets the actor name and token; a later claim
                                            must repeat the token. If identity.json exists but
                                            cannot be read, every claim is refused.
  POST /task   {"id", "repo", "task", "model"?}  header X-Inbox-Token required.
  GET  /status                               state, current task, queue, recent results.
  GET  /result/<id>                          result json plus the tail of the task log.
"""
import hmac, json, os, re, stat, subprocess, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

WORK = os.environ.get("WORK", "/work")
PRIV = os.path.join(WORK, ".inbox")
INBOX, OUT = (os.path.join(PRIV, d) for d in ("inbox", "out"))
IDENT = os.path.join(PRIV, "identity.json")
REPOS = os.path.join(WORK, "repos")
CLAUDE = os.environ.get("CLAUDE_BIN", "claude")
GIT_BASE = os.environ.get("GIT_BASE", "https://github.com")
# Total time for one task. Time spent suspended does not count: the clock is monotonic.
TIMEOUT = int(os.environ.get("TASK_TIMEOUT", "86400"))
# Placeholder value ("placeholder" in base64); the egress gateway swaps it for the real credential.
GIT_AUTH = "Authorization: Basic cGxhY2Vob2xkZXI="
NO_HOOKS = ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false"]
ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,63}$")
REPO_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")
ANSWER_FROM_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9-]{0,38}(,[A-Za-z0-9][A-Za-z0-9-]{0,38}){0,9}$")
MAX_BODY = 256 * 1024
RETRIES = int(os.environ.get("CLAUDE_RETRIES", "4"))          # resumes after transient API errors
RETRY_BASE = float(os.environ.get("CLAUDE_RETRY_BASE", "30"))  # seconds, doubled each time
MODELS = ("sonnet", "opus", "haiku")  # aliases: Claude Code maps each to the current model of its tier
DEFAULT_MODEL = os.environ.get("CLAUDE_TASK_MODEL", "sonnet")
if DEFAULT_MODEL not in MODELS:
    DEFAULT_MODEL = "sonnet"
RESUME_PROMPT = ("The previous turn was cut off by an API or network error. Continue the task "
                 "from where you stopped; do not redo finished steps.")
LOCK = threading.Lock()
WAKE = threading.Event()
STATE = {"state": "idle", "current": None}

PREAMBLE = (
    "You are an autonomous agent working in a fresh clone of {repo} at {path}, "
    "already on branch {branch} created from the default branch. Do the task below. "
    "Commit your work, push the branch, and open a pull request against the default "
    "branch with gh. Never merge, never push to the default branch, never force-push. "
    "If you need a decision from a person, open the pull request first (as a draft), then run "
    "`ask \"<your question>\"` in the foreground. It posts the question on the pull request and "
    "does not return until a person answers, which can take hours; it prints the answer. "
    "Do not poll for the answer yourself and do not give up early. If the call is cut off before "
    "an answer arrives, run the same command again: it will not post the question twice. "
    "End your reply with the PR URL, or with BLOCKED: <reason> if you cannot finish.\n\n"
    "Task:\n"
)


def _write_json(path, data):
    tmp = path + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(data, f, indent=1)
    os.replace(tmp, path)


def identity_status():
    """("none", None): nothing set up, a claim may set it. ("ok", {actor, token}). ("bad", None):
    something is there but unreadable or malformed: fail closed, no claim may replace it."""
    tf = os.environ.get("INBOX_TOKEN_FILE")
    if tf:
        actor = os.environ.get("INBOX_ACTOR", "actor")
        try:
            with open(tf) as f:
                tok = f.read().strip()
        except OSError:
            return "bad", None
        if len(tok) < 32 or not ID_RE.match(actor):
            return "bad", None
        return "ok", {"actor": actor, "token": tok}
    try:
        with open(IDENT) as f:
            d = json.load(f)
    except FileNotFoundError:
        return "none", None
    except (OSError, ValueError):
        return "bad", None
    if not isinstance(d, dict) or not isinstance(d.get("actor"), str) \
            or not isinstance(d.get("token"), str) or not d["token"]:
        return "bad", None
    return "ok", d


def identity():
    return identity_status()[1]


def queued():
    return sorted(
        (f[:-5] for f in os.listdir(INBOX) if f.endswith(".json")),
        key=lambda i: os.path.getmtime(os.path.join(INBOX, i + ".json")),
    )


def known(task_id):
    return any(os.path.exists(os.path.join(d, task_id + ".json")) for d in (INBOX, OUT))


def run(cmd, log, **kw):
    kw.setdefault("timeout", 600)
    return subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=log,
                          stderr=subprocess.STDOUT, check=True, **kw)


def step(log, msg):
    log.write(f"[inbox {time.strftime('%H:%M:%S')}] {msg}\n".encode())
    log.flush()


def prepare_repo(repo, branch, log):
    """Fresh clone per task, no hooks. Returns (path, default branch name)."""
    path = os.path.join(REPOS, repo.replace("/", "__"))
    os.makedirs(REPOS, exist_ok=True)
    run(["rm", "-rf", path], log)
    run(["git", *NO_HOOKS, "-c", f"http.https://github.com/.extraHeader={GIT_AUTH}",
         "clone", "-q", f"{GIT_BASE}/{repo}", path], log)
    head = subprocess.run(["git", "symbolic-ref", "--short", "refs/remotes/origin/HEAD"], cwd=path,
                          capture_output=True, text=True).stdout.strip() or "origin/main"
    run(["git", *NO_HOOKS, "checkout", "-q", "-B", branch, head], log, cwd=path)
    # The agent pushes from this clone: give it the placeholder header and an identity.
    for k, v in (("http.https://github.com/.extraHeader", GIT_AUTH),
                 ("user.name", "Starter agent"), ("user.email", "agent@users.noreply.github.com")):
        run(["git", "config", "--global", k, v], log)
    return path, head.split("/", 1)[-1]


def transient_api_error(j):
    """Claude gave up on an API or network error that a later retry can survive."""
    if not j.get("is_error"):
        return False
    st = j.get("api_error_status")
    return j.get("terminal_reason") == "api_error" or (isinstance(st, int) and (st >= 500 or st in (408, 429)))


def run_claude(args, cwd, env, log, timeout):
    proc = subprocess.Popen(args, cwd=cwd, env=env, start_new_session=True,
                            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=log)
    try:
        stdout, _ = proc.communicate(timeout=timeout)
    finally:
        try:  # background children Claude left behind
            os.killpg(proc.pid, 9)
        except (ProcessLookupError, PermissionError):
            pass
    return proc.returncode, stdout.decode(errors="replace")


def run_claude_task(prompt, path, env, log, res):
    """Claude with JSON output. A turn cut off by an API error is resumed in the same session."""
    deadline = time.monotonic() + TIMEOUT
    j, out, rc, cost, attempts = {}, "", None, 0.0, 0
    # --dangerously-skip-permissions: nobody can click "allow" in a headless run. The actor and
    # its egress policy are the sandbox, not Claude's permission prompts.
    model = ["--model", res.get("model") or DEFAULT_MODEL, "--dangerously-skip-permissions"]
    args = [CLAUDE, "-p", prompt, "--output-format", "json", *model]
    while True:
        attempts += 1
        rc, out = run_claude(args, path, env, log, max(1, deadline - time.monotonic()))
        step(log, f"claude exit {rc} (attempt {attempts})")
        log.write(out.encode())
        try:
            j = json.loads(out)
        except ValueError:
            j = {}
        cost += j.get("total_cost_usd") or 0
        sid = j.get("session_id") or res.get("session_id")
        res["session_id"] = sid
        if not transient_api_error(j) or attempts > RETRIES or not sid:
            break
        wait = min(RETRY_BASE * 2 ** (attempts - 1), 600)
        if time.monotonic() + wait >= deadline:
            break
        step(log, f"transient API error ({j.get('api_error_status')}); resuming session in {wait}s")
        time.sleep(wait)
        args = [CLAUDE, "-p", RESUME_PROMPT, "--resume", sid, "--output-format", "json", *model]
    res.update(cost_usd=round(cost, 6), attempts=attempts)
    return rc, j.get("result") or out, bool(j.get("is_error"))


def execute(task_id):
    spool = os.path.join(INBOX, task_id + ".json")
    with open(spool) as f:
        t = json.load(f)
    actor = (identity() or {}).get("actor", "actor")
    res = {"id": task_id, "repo": t["repo"], "actor": actor, "started": time.time(), "state": "running",
           "model": t.get("model") or DEFAULT_MODEL}
    _write_json(os.path.join(OUT, task_id + ".json"), res)
    branch = f"agent/{task_id}"
    fd = os.open(os.path.join(OUT, task_id + ".log"), os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
    with os.fdopen(fd, "ab") as log:
        try:
            step(log, "check inbox state")
            check_private()
            step(log, "prepare repo")
            path, _base = prepare_repo(t["repo"], branch, log)
            prompt = PREAMBLE.format(repo=t["repo"], path=path, branch=branch) + t["task"]
            env = dict(os.environ, TASK_ID=task_id, TASK_REPO=t["repo"], TASK_BRANCH=branch,
                       PYTHONDONTWRITEBYTECODE="1")
            if t.get("answer_from"):  # who may answer `ask`; without it `ask` refuses to wait
                env["ASK_ANSWER_FROM"] = t["answer_from"]
            step(log, "run claude")
            rc, text, failed = run_claude_task(prompt, path, env, log, res)
            blocked = "BLOCKED:" in text
            prs = sorted(set(re.findall(r"https://github\.com/[\w.-]+/[\w.-]+/pull/\d+", text)))
            res.update(exit=rc, result=text[-4000:], prs=prs,
                       state="done" if rc == 0 and not failed and not blocked else "failed")
        except subprocess.TimeoutExpired:
            res.update(state="failed", error=f"timeout after {TIMEOUT}s")
        except Exception as e:  # report every failure into the result, never crash the worker
            res.update(state="failed", error=f"{type(e).__name__}: {e}")
    res["finished"] = time.time()
    _write_json(os.path.join(OUT, task_id + ".json"), res)
    os.remove(spool)


def check_private():
    """Inbox state must still be a real dir with owner-only mode."""
    st = os.lstat(PRIV)
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid() or (st.st_mode & 0o777) != 0o700:
        raise RuntimeError(f"{PRIV} was tampered with (owner/mode/type changed); refusing to run tasks")


def worker():
    while True:
        ids = queued()
        if not ids:
            STATE.update(state="idle", current=None)
            WAKE.wait(30)
            WAKE.clear()
            continue
        STATE.update(state="busy", current=ids[0])
        execute(ids[0])


def recent(n=10):
    rs = []
    for f in os.listdir(OUT):
        if f.endswith(".json"):
            try:
                with open(os.path.join(OUT, f)) as fh:
                    rs.append(json.load(fh))
            except (OSError, ValueError):
                pass
    rs.sort(key=lambda r: r.get("started", 0), reverse=True)
    return [{k: r.get(k) for k in ("id", "repo", "state", "prs", "cost_usd", "started", "finished")}
            for r in rs[:n]]


def valid_task(d):
    """Error message for a bad POST /task body, or None."""
    tid, repo, task = d.get("id"), d.get("repo"), d.get("task")
    if not all(isinstance(x, str) for x in (tid, repo, task)) or not task.strip() \
            or not ID_RE.match(tid) or not REPO_RE.match(repo):
        return "need id [a-z0-9-], repo owner/name, non-empty task"
    model = d.get("model")
    if model is not None and model not in MODELS:
        return "model must be one of " + ", ".join(MODELS)
    af = d.get("answer_from")
    if af is not None and not (isinstance(af, str) and ANSWER_FROM_RE.match(af)):
        return "answer_from must be comma-separated GitHub logins"
    return None


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, code, data):
        b = json.dumps(data).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def body(self):
        raw = self.headers.get("Content-Length", "")
        if not raw.isdigit() or not 0 < int(raw) <= MAX_BODY:
            raise ValueError("need a Content-Length between 1 and 262144")
        d = json.loads(self.rfile.read(int(raw)))
        if not isinstance(d, dict):
            raise ValueError("body must be a JSON object")
        return d

    def authed(self):
        ident = identity()
        tok = self.headers.get("X-Inbox-Token", "")
        return bool(ident) and hmac.compare_digest(ident["token"].encode(), tok.encode())

    def do_GET(self):
        if not self.authed():
            return self.reply(401, {"error": "unauthorized"})
        if self.path == "/status":
            return self.reply(200, {"actor": identity()["actor"], **STATE, "queue": queued(),
                                    "recent": recent()})
        m = re.match(r"^/result/([a-z0-9-]{1,64})$", self.path)
        if m:
            p = os.path.join(OUT, m.group(1))
            if not os.path.exists(p + ".json"):
                return self.reply(404, {"error": "unknown task"})
            with open(p + ".json") as f:
                r = json.load(f)
            try:
                with open(p + ".log", errors="replace") as f:
                    r["log_tail"] = f.read()[-6000:]
            except OSError:
                pass
            return self.reply(200, r)
        self.reply(404, {"error": "not found"})

    def do_POST(self):
        if self.path == "/claim":
            try:
                d = self.body()
            except ValueError as e:
                return self.reply(400, {"error": str(e)})
            with LOCK:
                status, ident = identity_status()
                if status == "bad":
                    return self.reply(503, {"error": "inbox identity is unreadable: refusing claims"})
                if ident is None:
                    if not ID_RE.match(str(d.get("actor", ""))) or len(str(d.get("token", ""))) < 32:
                        return self.reply(400, {"error": "need actor name and a token of 32+ chars"})
                    _write_json(IDENT, {"actor": d["actor"], "token": d["token"]})
                    return self.reply(200, {"actor": d["actor"], "claimed": True})
                if not hmac.compare_digest(ident["token"].encode(), str(d.get("token", "")).encode()):
                    return self.reply(401, {"error": "already claimed"})
                return self.reply(200, {"actor": ident["actor"], "claimed": False})
        if not self.authed():  # before reading any body
            return self.reply(401, {"error": "unauthorized"})
        if self.path != "/task":
            return self.reply(404, {"error": "not found"})
        try:
            d = self.body()
        except ValueError as e:
            return self.reply(400, {"error": str(e)})
        bad = valid_task(d)
        if bad:
            return self.reply(400, {"error": bad})
        tid = d["id"]
        with LOCK:
            if known(tid):
                return self.reply(409, {"error": "task id exists"})
            _write_json(os.path.join(INBOX, tid + ".json"),
                        {"id": tid, "repo": d["repo"], "task": d["task"], "model": d.get("model"),
                         "answer_from": d.get("answer_from")})
        WAKE.set()
        self.reply(202, {"id": tid, "position": queued().index(tid) if tid in queued() else 0})


def setup_dirs():
    os.makedirs(PRIV, mode=0o700, exist_ok=True)
    os.chmod(PRIV, 0o700)
    for d in (INBOX, OUT):
        os.makedirs(d, mode=0o700, exist_ok=True)
    check_private()


def main():
    setup_dirs()
    threading.Thread(target=worker, daemon=True).start()
    port = int(os.environ.get("INBOX_PORT", "8700"))
    # Bound to every interface by default: Substrate's router reaches the actor over the pod
    # network, not over loopback, so 127.0.0.1 would cut it off (assumed from how the kit is
    # wired; it could not be checked here). Access is controlled by the token, not by the bind.
    # Set INBOX_BIND to a narrower address when the router's path allows it.
    bind = os.environ.get("INBOX_BIND", "0.0.0.0")
    ThreadingHTTPServer((bind, port), H).serve_forever()


if __name__ == "__main__":
    main()
