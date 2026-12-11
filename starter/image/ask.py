#!/usr/bin/env python3
"""ask: post a question on the task's pull request and wait until someone answers it.

    ask "Should a bare number like 90 mean seconds or minutes?"
    echo "long question" | ask -

The question is posted as a pull request comment that starts with "QUESTION:". The command then
polls the pull request until a later comment starts with "ANSWER:", prints the text after that
prefix on stdout and exits 0. Nothing else is printed on stdout.

While the command waits, the actor may be suspended with a memory snapshot. The process is frozen
in the middle of its wait and goes on from the same line after a resume, so the waiting costs
nothing. The same question text is never posted twice: running the same command again (for
example after a tool timeout) finds the earlier question and goes on waiting for its answer.
To ask the same thing a second time, change the wording.

Exit codes: 0 answered, 2 usage, no allow-list or no pull request, 3 timed out, 4 GitHub cannot be reached.

Environment:
  TASK_REPO         owner/name of the repository (set by the inbox)
  TASK_BRANCH       branch whose open pull request gets the question (set by the inbox)
  ASK_POLL          seconds between polls, default 20
  ASK_TIMEOUT       seconds to wait in total, default 604800 (7 days); counted on a clock that
                    stands still while the actor is suspended
  ASK_ANSWER_FROM   comma-separated GitHub logins whose ANSWER: comments count. Required: with
                    no list, ask refuses to wait (exit 2), because on a public repository anyone
                    could otherwise inject instructions. starter-agent run sets it for every
                    task (default: the repository owner). A comment also has to come from a
                    user whose author_association is OWNER, MEMBER or COLLABORATOR.
  ASK_STATE_DIR     where the id of the posted question comment is kept, default
                    $WORK/ask-state/$TASK_ID. Only that comment counts as the question.

Standard library only; it calls the `gh` command line tool for GitHub.
"""
import hashlib
import json
import os
import subprocess
import sys
import time

QUESTION_PREFIX = "QUESTION:"
ANSWER_PREFIX = "ANSWER:"
MARKER = "<!-- ask-id:{} -->"
MAX_QUESTION = 4000
# author_association values of a comment author that may answer (the login must be listed too).
TRUSTED_ASSOCIATIONS = frozenset({"OWNER", "MEMBER", "COLLABORATOR"})


def question_id(text):
    """Short stable id of a question text, so a repeated call finds its own comment."""
    return hashlib.sha256(text.strip().encode("utf-8")).hexdigest()[:12]


def question_body(text):
    """The comment body to post: QUESTION: first, then the text, then a hidden id marker."""
    text = text.strip()
    return f"{QUESTION_PREFIX} {text}\n\n{MARKER.format(question_id(text))}"


def parse_answer(body):
    """The answer text of a comment that starts with ANSWER:, else None. Empty answers are None."""
    if not isinstance(body, str):
        return None
    body = body.lstrip()
    if not body.startswith(ANSWER_PREFIX):
        return None
    text = body[len(ANSWER_PREFIX):].strip()
    return text or None


def parse_paginated(text):
    """`gh api --paginate` prints one JSON array per page, back to back. Returns one list."""
    out, dec, i, n = [], json.JSONDecoder(), 0, len(text)
    while i < n:
        while i < n and text[i].isspace():
            i += 1
        if i >= n:
            break
        page, i = dec.raw_decode(text, i)
        if isinstance(page, list):
            out.extend(page)
        else:
            raise ValueError("expected a JSON array per page")
    return out


def find_question(comments, qid):
    """The first comment that starts with QUESTION: and carries this question's marker, else None.

    This matches the text only, so anyone can forge such a comment: `ask` itself uses
    find_own_question.
    """
    marker = MARKER.format(qid)
    for c in sorted(comments, key=lambda c: c.get("id", 0)):
        body = (c.get("body") or "").lstrip()
        if body.startswith(QUESTION_PREFIX) and marker in body:
            return c
    return None


def find_own_question(comments, qid, comment_id=None, login=None):
    """The question comment this agent posted, else None.

    With the recorded `comment_id`, only that comment counts. Without it (a re-run that lost its
    state file), the marker must be on a comment written by `login`, the agent's own account.
    With neither, nothing matches.
    """
    marker = MARKER.format(qid)
    for c in sorted(comments, key=lambda c: c.get("id", 0)):
        body = (c.get("body") or "").lstrip()
        if not (body.startswith(QUESTION_PREFIX) and marker in body):
            continue
        if comment_id is not None:
            if c.get("id") == comment_id:
                return c
        elif login and ((c.get("user") or {}).get("login") or "").lower() == login.lower():
            return c
    return None


def find_answer(comments, question, allowed=None, associations=None):
    """Text of the first ANSWER: comment posted after the question, else None.

    "After" means a higher comment id. When `allowed` is a set of logins (compared in lower
    case), comments from anyone else are ignored. When `associations` is a set, the comment's
    author_association must be in it too.
    """
    for c in sorted(comments, key=lambda c: c.get("id", 0)):
        if c.get("id", 0) <= question.get("id", 0):
            continue
        if allowed is not None and ((c.get("user") or {}).get("login") or "").lower() not in allowed:
            continue
        if associations is not None and c.get("author_association") not in associations:
            continue
        text = parse_answer(c.get("body"))
        if text:
            return text
    return None


def allowed_logins(value):
    """ASK_ANSWER_FROM value -> set of lower-case logins, or None for "anyone"."""
    names = {n.strip().lower() for n in (value or "").split(",") if n.strip()}
    return names or None


def gh(*args, stdin=None):
    r = subprocess.run(["gh", *args], input=stdin, capture_output=True, text=True, timeout=120)
    if r.returncode != 0:
        raise RuntimeError((r.stderr or r.stdout).strip()[-400:] or f"gh exited {r.returncode}")
    return r.stdout


def pr_number(repo, branch):
    out = gh("pr", "list", "-R", repo, "--head", branch, "--state", "open",
             "--json", "number", "--limit", "1")
    prs = json.loads(out or "[]")
    return prs[0]["number"] if prs else None


def comments_of(repo, number):
    return parse_paginated(gh("api", "--paginate", f"repos/{repo}/issues/{number}/comments?per_page=100"))


def post_comment(repo, number, body):
    """Post a comment and return its id, taken from the API response."""
    out = gh("api", "-X", "POST", f"repos/{repo}/issues/{number}/comments", "--input", "-",
             stdin=json.dumps({"body": body}))
    return json.loads(out)["id"]


def my_login():
    """The agent's own GitHub login, or "" when the token cannot say (a GitHub App installation
    token gets 403 on /user). The login is only a fallback for finding an earlier question, so
    not knowing it must never stop a question from being posted."""
    try:
        return json.loads(gh("api", "user")).get("login") or ""
    except (RuntimeError, ValueError, subprocess.TimeoutExpired) as e:
        log(f"cannot read the agent's own login ({e}); posting without the login fallback")
        return ""


def state_path():
    base = os.environ.get("ASK_STATE_DIR") or os.path.join(
        os.environ.get("WORK", "/work"), "ask-state", os.environ.get("TASK_ID") or "task")
    return os.path.join(base, "questions.json")


def load_state(path):
    try:
        with open(path) as f:
            d = json.load(f)
        return d if isinstance(d, dict) else {}
    except (OSError, ValueError):
        return {}


def save_state(path, state):
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    tmp = path + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(state, f)
    os.replace(tmp, path)


def log(msg):
    print(f"[ask] {msg}", file=sys.stderr, flush=True)


def main(argv):
    args = argv[1:]
    if len(args) != 1 or args[0] in ("-h", "--help"):
        print(__doc__.split("\n\n")[0] + '\n\nusage: ask "question"   (or: ask -  to read it from stdin)',
              file=sys.stderr)
        return 2
    text = sys.stdin.read() if args[0] == "-" else args[0]
    text = text.strip()
    if not text or len(text) > MAX_QUESTION:
        log(f"the question must be 1 to {MAX_QUESTION} characters")
        return 2
    repo, branch = os.environ.get("TASK_REPO"), os.environ.get("TASK_BRANCH")
    if not repo or not branch:
        log("TASK_REPO and TASK_BRANCH are not set: ask works only inside an inbox task")
        return 2
    poll = float(os.environ.get("ASK_POLL", "20"))
    timeout = float(os.environ.get("ASK_TIMEOUT", str(7 * 24 * 3600)))
    allowed = allowed_logins(os.environ.get("ASK_ANSWER_FROM"))
    if allowed is None:
        log("ASK_ANSWER_FROM is not set: refusing to wait for an answer from anyone. Set it to the "
            "GitHub logins that may answer (starter-agent run does this for every task)")
        return 2
    deadline = time.monotonic() + timeout
    qid = question_id(text)
    try:
        number = pr_number(repo, branch)
    except (RuntimeError, ValueError, subprocess.TimeoutExpired) as e:
        log(f"cannot list pull requests: {e}")
        return 4
    if number is None:
        log(f"no open pull request for branch {branch}: open a draft pull request first, then ask")
        return 2
    spath = state_path()
    state = load_state(spath)
    question = None
    login = None
    posted = False  # this process already posted it: never post again, only wait for it to show up
    failures = 0
    while True:
        try:
            comments = comments_of(repo, number)
            if question is None:
                known = state.get(qid)
                if not isinstance(known, int):
                    known = None
                    if login is None:  # no record of our own comment: fall back to our login
                        login = my_login()
                question = find_own_question(comments, qid, known, login)
                if question is None and not posted:
                    cid = post_comment(repo, number, question_body(text))
                    posted = True
                    state[qid] = cid
                    save_state(spath, state)
                    question = {"id": cid}
                    log(f"question posted on pull request #{number}; waiting for an ANSWER: comment")
                elif question is not None:
                    state[qid] = question["id"]
                    save_state(spath, state)
                    log(f"waiting for an ANSWER: comment on pull request #{number}")
            answer = None if question is None else find_answer(
                comments, question, allowed, TRUSTED_ASSOCIATIONS)
            if answer is not None:
                print(answer)
                return 0
            failures = 0  # only a whole round without an error resets the count
        except (RuntimeError, ValueError, subprocess.TimeoutExpired) as e:
            # A resume can leave the network unready for a moment: keep trying until the deadline.
            failures += 1
            log(f"GitHub call failed ({e}); retrying")
            if failures >= 30:
                return 4
        if time.monotonic() + poll >= deadline:
            log("no answer before the timeout")
            return 3
        time.sleep(poll)


if __name__ == "__main__":
    sys.exit(main(sys.argv))
