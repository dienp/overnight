#!/bin/sh
# Builds Sources/hook and checks what it writes for every agent's events, then
# fuzzes it under AddressSanitizer. Only touches a temp directory.
#
#   sh scripts/test-hook.sh

set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
CC="xcrun --sdk macosx clang -Wall -Wextra -Werror -Os -mmacosx-version-min=12.0"
$CC "$ROOT/Sources/hook/main.c" -o "$T/hook" || exit 1
$CC -g -fsanitize=address,undefined -fno-sanitize-recover=all "$ROOT/Sources/hook/main.c" -o "$T/hook-asan" || exit 1

/usr/bin/python3 -I - "$T" <<'PY'
import json, os, random, re, select, stat, subprocess, sys, tempfile, threading, time
from concurrent.futures import ThreadPoolExecutor

T = sys.argv[1]
HOOK, ASAN = T + "/hook", T + "/hook-asan"
ENV = {"PATH": "/usr/bin:/bin", "HOME": T + "/home"}
counts = {True: 0, False: 0}
lock = threading.Lock()
serial = iter(range(10**9))

def check(ok, what, detail=""):
    with lock:
        counts[bool(ok)] += 1
        print(("ok    " if ok else "FAIL  ") + what + ("" if ok else ": %s" % (detail,)))

def new_root(connected=True):
    with lock: root = "%s/r%d" % (T, next(serial))
    os.makedirs(root + "/s" if connected else root)
    return root

class Run:
    """One hook invocation in a fresh state directory (or a given one)."""
    def __init__(self, agent, payload, env={}, root=None, exe=HOOK, args=None):
        self.root = root or new_root()
        data = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
        # From a file: fed through a pipe, a busy machine can take longer than the hook waits.
        with tempfile.TemporaryFile(dir=T) as f:
            f.write(data); f.seek(0)
            p = subprocess.run([exe] + (args if args is not None else [agent, self.root]), stdin=f,
                               capture_output=True, env={**ENV, **env})
        self.code, self.out, self.err = p.returncode, p.stdout.decode(), p.stderr
        s = self.root + "/s"
        self.names = sorted(os.listdir(s)) if os.path.isdir(s) else []
        self.raw = open(s + "/" + self.names[0], "rb").read() if self.names else b""
        self.lines = self.raw.decode().split("\n")[:-1]
        self.kv = dict(l.split("=", 1) for l in self.lines)
        self.quiet = self.code == 0 and self.err == b""
    def fields(self):
        return {k: v for k, v in self.kv.items() if k not in ("v", "agent", "pid", "start", "at")}

def same(run, want, what):
    check(run.quiet and run.fields() == want, what, (run.code, run.err, run.fields()))

SECRET = "TOPSECRET"

# MARK: Realistic events

def agents():
    r = Run("claude", {"session_id": "5f3e-1", "transcript_path": "/u/.claude/p/5f3e-1.jsonl", "cwd": "/u/code",
        "permission_mode": "default", "hook_event_name": "Stop", "stop_hook_active": False,
        "last_assistant_message": SECRET, "background_tasks": [{"id": "b1", "command": SECRET}], "session_crons": []})
    same(r, {"session": "5f3e-1", "transcript": "/u/.claude/p/5f3e-1.jsonl", "cwd": "/u/code", "event": "Stop",
             "background": "1"}, "claude Stop with a background task")
    check(r.lines[0] == "v=1" and r.lines[1] == "agent=claude", "v=1 comes first, then the agent", r.lines)
    check(r.names == ["claude-5f3e-1"], "one file named after agent and session", r.names)
    check(abs(int(r.kv["at"]) - time.time() * 1000) < 5000, "at= is now in ms", r.kv)
    st = os.stat(r.root + "/s/claude-5f3e-1")
    check(stat.S_IMODE(st.st_mode) == 0o600 and stat.S_IMODE(os.stat(r.root + "/t").st_mode) == 0o700, "private modes")
    check(os.listdir(r.root + "/t") == [], "temp file moved away")
    check(r.out == "", "claude: nothing on stdout", r.out)
    same(Run("claude", {"session_id": "a", "hook_event_name": "UserPromptSubmit", "prompt": SECRET, "cwd": "/c"}),
         {"session": "a", "event": "UserPromptSubmit", "cwd": "/c"}, "claude UserPromptSubmit without the prompt")
    same(Run("claude", {"session_id": "a", "hook_event_name": "PreToolUse", "tool_name": "Bash", "agent_id": "ag1",
                        "agent_type": "Explore", "tool_input": {"command": SECRET}}),
         {"session": "a", "event": "PreToolUse", "tool": "Bash", "sub": "ag1"}, "claude subagent tool call")
    same(Run("claude", {"session_id": "a", "hook_event_name": "Stop", "agent_type": "reviewer"}),
         {"session": "a", "event": "Stop"}, "agent_type alone is no subagent")
    same(Run("claude", {"session_id": "a", "hook_event_name": "Notification", "message": SECRET,
                        "notification_type": "permission_prompt"}),
         {"session": "a", "event": "Notification", "note": "permission_prompt"}, "claude Notification")
    same(Run("claude", {"session_id": "a", "hook_event_name": "StopFailure", "error": "rate_limit",
                        "error_details": SECRET}),
         {"session": "a", "event": "StopFailure", "error": "rate_limit"}, "claude StopFailure")
    same(Run("claude", {"session_id": "a", "hook_event_name": "SessionEnd", "reason": "logout"}),
         {"session": "a", "event": "SessionEnd", "reason": "logout"}, "SessionEnd is written too")
    r = Run("codex", {"session_id": "019a", "turn_id": "t7", "transcript_path": None, "cwd": "/w", "model": "gpt",
                      "hook_event_name": "SessionStart", "source": "resume"})
    same(r, {"session": "019a", "turn": "t7", "cwd": "/w", "event": "SessionStart", "source": "resume"},
         "codex SessionStart, null is absent")
    r = Run("grok", {"hookEventName": "pre_tool_use", "hook_event_name": "PreToolUse", "sessionId": "g1",
                     "workspaceRoot": "/ws", "promptId": "p1", "toolName": "Shell", "transcriptPath": "/t",
                     "subagentType": "explore", "notificationType": "idle", "toolInput": {"command": SECRET}},
            {"GROK_HOOK_EVENT": "pre_tool_use"})
    same(r, {"event": "PreToolUse", "session": "g1", "cwd": "/ws", "turn": "p1", "tool": "Shell", "transcript": "/t",
             "sub": "explore", "note": "idle"}, "grok camel keys, snake event name wins")
    same(Run("grok", {"session_id": "snake", "sessionId": "camel", "cwd": "/a", "workspaceRoot": "/b"}),
         {"session": "snake", "cwd": "/a"}, "both spellings: snake wins when first")
    same(Run("grok", {"sessionId": "camel", "session_id": "snake", "workspaceRoot": "/b", "cwd": "/a"}),
         {"session": "snake", "cwd": "/a"}, "both spellings: snake wins when last")
    same(Run("grok", {"sessionId": "camel", "session_id": None}), {"session": "camel"}, "a null never wins")
    r = Run("window", {"conversation_id": "c1", "generation_id": "g9", "hook_event_name": "beforeSubmitPrompt",
                       "cursor_version": "2.1", "workspace_roots": ["/one", "/two"], "prompt": SECRET})
    same(r, {"session": "c1", "turn": "g9", "event": "beforeSubmitPrompt", "cwd": "/one", "cursor": "1"},
         "window beforeSubmitPrompt, first workspace root")
    check(json.loads(r.out) == {"continue": True}, "window: tells it to continue", r.out)
    r = Run("window", {"conversation_id": "c1", "hook_event_name": "stop", "status": "completed", "loop_count": 0,
                       "workspace_roots": []})
    same(r, {"session": "c1", "event": "stop", "status": "completed"}, "window stop, no workspace")
    check(json.loads(r.out) == {}, "window: {} otherwise", r.out)

def dedupe():
    p = {"session_id": "a", "hook_event_name": "Stop"}
    for agent in ("claude", "codex", "window"):
        r = Run(agent, p, {"GROK_HOOK_EVENT": "stop"})
        check(r.quiet and not r.names, "%s hook run by Grok: ignored" % agent, r.names)
    check(Run("grok", p, {"GROK_HOOK_EVENT": "stop"}).names, "grok's own: kept")
    check(Run("window", {**p, "cursor_version": "3"}, {"GROK_HOOK_EVENT": "stop"}).names, "the Agents Window's own: kept")
    r = Run("claude", {**p, "error": "rm: /secret: denied", "reason": "x" * 49})
    same(r, {"session": "a", "event": "Stop"}, "error and reason: codes only, never text")
    check(Run("grok", p).names, "grok without the variable: kept")
    big = json.dumps({**p, "prompt": "x" * 1000000}).encode()
    for agent, env in (("claude", {"GROK_HOOK_EVENT": "x"}), ("nonsense", {})):
        r, w = os.pipe()
        child = subprocess.Popen([HOOK, agent, new_root()], stdin=r, env={**ENV, **env})
        os.close(r)
        try: sent = sum(os.write(w, big[i:i + 65536]) for i in range(0, len(big), 65536))
        except BrokenPipeError: sent = -1
        os.close(w)
        check(child.wait() == 0 and sent == len(big), "%s: input drained even when ignored" % agent, sent)
    c = {**p, "cursor_version": "2.1"}
    r = Run("claude", c)
    check(r.quiet and not r.names and not os.path.exists(r.root + "/t"), "claude's hook run by Cursor: ignored")
    check(Run("window", c).names, "the window's own: kept")
    check(Run("claude", {**p, "cursor_version": None}).names, "cursor_version null: not Cursor")
    check(not Run("mystery", p).names and not Run("", p, args=[]).names, "unknown or missing agent: ignored")

def text_handling():
    def one(raw, want, what, key="session_id"):
        same(Run("claude", b'{"session_id":"s","turn_id":"' + raw + b'"}'), {"session": "s", **({"turn": want} if want else {})}, what)
    one("d\u00e9j\u00e0 \u65e5\u672c \U0001F600".encode(), "d\u00e9j\u00e0 \u65e5\u672c \U0001F600", "raw UTF-8")
    one(rb'\u00e9\u65E5\ud83d\ude00', "\u00e9\u65e5\U0001F600", "\\u escapes and a surrogate pair")
    one(rb'a\ud83dx', "a\ufffdx", "lone high surrogate")
    one(rb'a\ude00x', "a\ufffdx", "lone low surrogate")
    one(rb'a\ud83d\ud83d\ude00', "a\ufffd\U0001F600", "high surrogate before a pair")
    one(rb'a\ud83d', "a\ufffd", "high surrogate at the end")
    one(rb'q\"\\\/z', 'q"\\/z', "escaped quote, backslash and slash")
    one(rb'a\nturn=b\r\t\u0000\u007fc', "a turn=b    c", "control characters can't start a new line")
    one(rb'\u12', "\ufffd", "broken \\u escape doesn't swallow the quote")
    one(b"a\xff\xc3b\xed\xa0\x80", "a??b???", "invalid UTF-8 is replaced")
    one(b"", None, "empty string is absent")
    same(Run("claude", b'{"session\\u005fid":"s"}'), {"session": "s"}, "escaped key")
    r = Run("claude", {"session_id": "s", "turn_id": "x" + "\u65e5" * 500, "source": "y" * 5000})
    check(r.kv["turn"] == "x" + "\u65e5" * 340 and r.kv["source"] == "y" * 1023, "long values cut between characters",
          (len(r.kv["turn"]), len(r.kv["source"])))
    r = Run("claude", {"session_id": "s", "cwd": "/" + "d" * 1023, "transcript_path": "/" + "t" * 1022})
    check("cwd" not in r.kv and len(r.kv["transcript"]) == 1023, "a path that's too long is dropped, not cut")
    check(not Run("claude", {"session_id": "s" * 1024}).names, "same for the session")
    same(Run("claude", b' {"session_id" : 12 , "turn_id":-1.5e3,"status":true,"reason" :false\n, "source":nul,"error":5}'),
         {"session": "12", "turn": "-1.5e3", "status": "true", "reason": "false"}, "numbers and booleans as written")

def nesting():
    fake = {"session_id": "FAKE", "cwd": "FAKE", "hook_event_name": "FAKE", "cursor_version": "FAKE",
            "background_tasks": [1], "ask": "FAKE", "tool_input": {"ask": "FAKE"}}
    r = Run("claude", {"a": fake, "tool_input": {k: v for k, v in fake.items() if k != "ask"}, "b": [fake, [fake]],
                       "session_id": "real", "tool_response": fake})
    same(r, {"session": "real"}, "keys further down are not captured")
    same(Run("claude", b'[{"session_id":"x"}]'), {}, "top-level array: nothing")
    same(Run("claude", b'"{\\"session_id\\":\\"x\\"}"'), {}, "top-level string: nothing")
    same(Run("claude", b'{"session_id":"x"}{"session_id":"y"}'), {"session": "x"}, "only the first object counts")
    prompt = ('"session_id":"FAKE","cursor_version":"1"}, {"session_id": "FAKE\\" \\\\" \n' + SECRET) * 16000
    r = Run("claude", {"prompt": prompt, "session_id": "real", "tool_input": {"x": prompt}, "cwd": "/w"})
    check(len(prompt) > 10**6, "the big prompt is over 1 MB")
    same(r, {"session": "real", "cwd": "/w"}, "1 MB prompt full of fake keys and quotes")
    deep = b'{"x":' + b'[{"session_id":' * 100000 + b'1' + b'}]' * 100000 + b',"session_id":"real"}'
    same(Run("claude", deep), {"session": "real"}, "200,000 levels deep")
    def flags(want, what, **p):
        same(Run("claude", {"session_id": "s", **p}), {"session": "s", **want}, what)
    bg, asks = {"background": "1"}, {"ask": "1"}
    flags({}, "empty background arrays", background_tasks=[], session_crons=[], backgroundTasks=[], sessionCrons=[])
    flags({}, "background_tasks null, or not an array", background_tasks=None, session_crons={"a": 1})
    flags(bg, "one background task", background_tasks=[{}], session_crons=[])
    flags(bg, "one cron, camel case", sessionCrons=["x"], session_crons=[])
    flags(bg, "array of arrays", backgroundTasks=[[]])
    flags(asks, "ask with text", tool_input={"a": {"ask": ""}, "ask": " \n which? ", "b": 1})
    flags(asks, "ask, camel case", toolInput={"ask": "x" * 5000})
    flags({}, "blank ask", tool_input={"ask": " \n\t "})
    flags({}, "no ask, or not a string", tool_input={"ask": {"ask": "x"}, "b": "ask"}, toolInput={"ask": 5})
    flags({}, "ask at the top level", ask="x")
    same(Run("window", {"session_id": "s", "workspace_roots": [{"x": "/no"}, "/two"]}), {"session": "s"},
         "workspace_roots with something else first")

def broken_input():
    full = json.dumps({"session_id": "s1", "cwd": "/w", "prompt": SECRET, "hook_event_name": "Stop"}).encode()
    runs = [Run("claude", full[:n]) for n in range(len(full))]
    check(all(r.quiet for r in runs), "cut at every byte: exits 0")
    check(all(r.kv.get("session", "s1") == "s1" and r.kv.get("cwd", "/w") == "/w" for r in runs), "and never half a value")
    same(runs[-1], {"session": "s1", "cwd": "/w", "event": "Stop"}, "what came before the cut is kept")
    for data, what in ((b"", "empty stdin"), (b"\0" * 1000, "zeros"), (os.urandom(100000), "random bytes"),
                       (b"}}}]]]", "closing brackets"), (b'"', "one quote"), (b"\\", "one backslash")):
        r = Run("claude", data)
        check(r.quiet and not r.names, what + ": nothing written", r.names)
    same(Run("claude", b'\xef\xbb\xbfjunk {"session_id":"s"}'), {"session": "s"}, "junk before the object")
    w = Run("window", b"")
    check(w.quiet and w.out.strip() == "{}", "window: answers even an empty event")

def files():
    r = Run("claude", {"session_id": "../../../etc/x y\u00e9", "cwd": "/"})
    check(r.names == ["claude-.._.._.._etc_x_y__"], "path traversal in the session id", r.names)
    r = Run("claude", {"session_id": "s" * 300})
    check(r.names == ["claude-" + "s" * 128], "file name limited to 128 characters of session")
    r = Run("window", {"session_id": "a", "hook_event_name": "stop"}, root=new_root(False))
    check(r.quiet and r.out.strip() == "{}" and os.listdir(r.root) == [], "no s/: writes nothing, still answers")
    gone = T + "/nowhere"
    r = Run("claude", {"session_id": "a"}, root=gone)
    check(r.quiet and not os.path.exists(gone), "no state directory: not created")
    check(Run("claude", {"cwd": "/x"}).names == [], "no session: writes nothing")
    home = T + "/home1"; os.makedirs(home + "/.overnight/s")
    Run("claude", {"session_id": "a"}, {"HOME": home}, args=["claude"])
    check(os.listdir(home + "/.overnight/s") == ["claude-a"], "default root is ~/.overnight")
    a, b = new_root(), new_root()
    Run("claude", {"session_id": "a"}, {"OVERNIGHT_STATE": b}, root=a)
    check(os.listdir(a + "/s") == [] and os.listdir(b + "/s") == ["claude-a"], "OVERNIGHT_STATE overrides the argument")
    # A leftover temp file, or a symlink planted there, under the hook's own pid.
    root = new_root(); os.mkdir(root + "/t"); victim = root + "/victim"; open(victim, "w").write("precious")
    script = 'ln -s "%s" "%s/t/$$"; exec "%s" claude "%s"' % (victim, root, HOOK, root)
    p = subprocess.run(["/bin/sh", "-c", script], input=b'{"session_id":"a"}', env=ENV, capture_output=True)
    check(p.returncode == 0 and os.listdir(root + "/s") == ["claude-a"] and open(victim).read() == "precious"
          and not os.path.islink(root + "/s/claude-a"), "stale temp file replaced, symlink not followed")
    root = new_root(); os.chmod(root + "/s", 0o500)
    r = Run("claude", {"session_id": "a"}, root=root); os.chmod(root + "/s", 0o700)
    check(r.quiet and os.listdir(root + "/t") == [], "s/ not writable: exits 0, no temp file left")

    # The app's side: one wake-up per event, and the file is complete by then.
    root = new_root(); fd = os.open(root + "/s", os.O_RDONLY); kq = select.kqueue()
    kq.control([select.kevent(fd, select.KQ_FILTER_VNODE, select.KQ_EV_ADD | select.KQ_EV_CLEAR, select.KQ_NOTE_WRITE)], 0)
    good = 0
    for i in range(20):
        child = subprocess.Popen([HOOK, "claude", root], stdin=subprocess.PIPE, env=ENV)
        child.stdin.write(json.dumps({"session_id": "a", "turn_id": str(i)}).encode()); child.stdin.close()
        first = kq.control(None, 1, 5)
        whole = open(root + "/s/claude-a").read().endswith("turn=%d\n" % i)
        child.wait()
        good += bool(first) and whole and kq.control(None, 1, 0.01) == []
    check(good == 20, "20 events: 20 directory changes, each with a complete file", good)

def processes():
    me = str(os.getpid())
    born = subprocess.run(["/bin/ps", "-o", "lstart=", "-p", me], capture_output=True, text=True, env={**ENV, "LC_ALL": "C"}).stdout
    r = Run("claude", {"session_id": "a"})
    check(r.kv["pid"] == me, "pid is the parent's", r.kv)
    check(abs(int(r.kv["start"]) - time.mktime(time.strptime(born.strip()))) <= 1, "start is when it was launched")
    for shells in (["sh"], ["zsh", "bash"], ["bash", "dash", "zsh", "sh"]):
        # Each shell runs the next from a variable; "; true" keeps it from being replaced by it.
        root = new_root(); env = {**ENV, "C0": '"%s" claude "%s"; true' % (HOOK, root)}
        for i, sh in enumerate(reversed(shells[1:])): env["C%d" % (i + 1)] = '/bin/%s -c "$C%d"; true' % (sh, i)
        subprocess.run(["/bin/" + shells[0], "-c", env["C%d" % (len(shells) - 1)]], input=b'{"session_id":"a"}', env=env)
        text = open(root + "/s/claude-a").read()
        check("\npid=%s\n" % me in text, "found behind " + ", ".join(shells), text)

def stuck():
    r, w = os.pipe(); t = time.time()
    child = subprocess.Popen([HOOK, "claude", new_root()], stdin=r, stderr=subprocess.PIPE, env=ENV)
    os.write(w, b'{"session_id":"a"')
    code = child.wait(); took = time.time() - t
    check(code == 0 and 1 < took < 3.5, "stdin that never ends: gives up after 2 s with exit 0", (code, took))
    p = subprocess.run(["/bin/sh", "-c", '"%s" window "%s" >&- 2>&- <&-' % (HOOK, new_root())], env=ENV)
    check(p.returncode == 0, "stdin, stdout and stderr closed: exit 0")
    r, w = os.pipe(); os.close(r)
    p = subprocess.run([HOOK, "window", new_root()], input=b"{}", stdout=w, env=ENV); os.close(w)
    check(p.returncode == 0, "nobody reading stdout: exit 0")

groups = [agents, dedupe, text_handling, nesting, broken_input, files, processes, stuck]
with ThreadPoolExecutor(len(groups)) as pool:
    for g, f in [(g, pool.submit(g)) for g in groups]:
        try: f.result()
        except Exception as e: check(False, g.__name__, repr(e))

# MARK: Fuzzing

ALIASES = {"session": ["session_id", "sessionId", "conversation_id"], "event": ["hook_event_name", "hookEventName"],
    "cwd": ["cwd", "workspaceRoot"], "transcript": ["transcript_path", "transcriptPath"],
    "turn": ["turn_id", "prompt_id", "promptId", "generation_id"], "sub": ["agent_id", "agentId", "subagentType"],
    "tool": ["tool_name", "toolName"], "note": ["notification_type", "notificationType"], "error": ["error"],
    "reason": ["reason"], "source": ["source"], "status": ["status"]}
KEYS = [k for ks in ALIASES.values() for k in ks] + ["workspace_roots", "background_tasks", "backgroundTasks",
    "session_crons", "sessionCrons", "cursor_version", "tool_input", "toolInput", "ask", "prompt", "agent_type"]
CHARS = ["a", "/", " ", '"', "\\", "\n", "{", "}", "[", "]", ":", ",", "\u00e9", "\u65e5", "\U0001F600", "\x7f", "\\u12"]

def text(r): return "".join(r.choice(CHARS) for _ in range(r.choice([0, 1, 3, 10, 10, 400, 1100])))
def anything(r, depth=0):
    k = r.randrange(9 if depth < 4 else 6)
    if k < 3: return text(r)
    if k < 6: return r.choice([None, True, False, 0, -12.5, 10**12])
    if k == 6: return [anything(r, depth + 1) for _ in range(r.randrange(4))]
    return {r.choice(KEYS): anything(r, depth + 1) for _ in range(r.randrange(6))}
def document(r):
    d = {r.choice(KEYS): anything(r) for _ in range(r.randrange(14))}
    if r.random() < .8: d["session_id"] = "s%d" % r.randrange(9)
    return d

def clean(s):
    return "".join(" " if ord(c) < 32 or ord(c) == 127 else c for c in s)
def expected(d):
    """The contract, written a second time on top of a real JSON parser."""
    out = {}
    for name, keys in ALIASES.items():
        for k in keys + (["workspace_roots"] if name == "cwd" else []):
            v = d.get(k)
            if k == "workspace_roots": v = v[0] if isinstance(v, list) and v and isinstance(v[0], str) else None
            if isinstance(v, (bool, int, float)): v = None if name == "error" else json.dumps(v)
            if not isinstance(v, str) or v == "": continue
            b = v.encode()
            if len(b) > 1023:
                if name in ("session", "cwd", "transcript"): continue
                v = b[:1023].decode(errors="ignore")
            if name in ("error", "reason") and not re.fullmatch(r"[A-Za-z0-9_-]{1,48}", v): break
            out[name] = clean(v); break
    if any(isinstance(d.get(k), list) and d[k] for k in KEYS if "ackground" in k or "rons" in k): out["background"] = "1"
    if d.get("cursor_version") is not None: out["cursor"] = "1"
    for k in ("tool_input", "toolInput"):
        a = d[k].get("ask") if isinstance(d.get(k), dict) else None
        if isinstance(a, str) and a[:1000].strip(" \n"): out["ask"] = "1"
    return out if "session" in out else {}

def differential(seed):
    r = random.Random(seed); d = document(r)
    raw = json.dumps(d, ensure_ascii=r.random() < .5, indent=r.choice([None, 2])).encode()
    run = Run("window", raw, exe=ASAN)
    return None if run.quiet and run.fields() == expected(d) else (seed, run.code, run.err[-600:], run.fields(), expected(d))

def mutated(seed):
    r = random.Random(seed); b = bytearray(json.dumps(document(r), ensure_ascii=r.random() < .5).encode())
    for _ in range(r.choice([1, 2, 5, 30])):
        i = r.randrange(len(b) + 1); k = r.randrange(5)
        if k == 0: b[i:i] = bytes([r.randrange(256)])
        elif k == 1: del b[i:i + r.randrange(1, 9)]
        elif k == 2 and i < len(b): b[i] = r.choice(b'"\\{}[]:,u\0\xff')
        elif k == 3: j = r.randrange(len(b) + 1); b[i:i] = b[j:j + r.randrange(60)]
        elif k == 4: b[i:i] = r.choice([b"\\u", b"\\ud83d", b"\\ude00", b'"session_id":"', b"[[", b"\xf0\x9f"])
    if r.random() < .1: del b[r.randrange(len(b) + 1):]
    agent = r.choice(["claude", "codex", "grok", "window"])
    try: run = Run(agent, bytes(b), exe=ASAN)
    except Exception as e: return (seed, repr(e)) # not UTF-8, or a line that isn't key=value
    return None if run.quiet and len(run.names) <= 1 else (seed, run.code, run.err[-600:])

base = random.randrange(10**9)
with ThreadPoolExecutor((os.cpu_count() or 4) * 2) as pool:
    for f, n, what in ((differential, 600, "random events match a second implementation"),
                       (mutated, 3000, "mutated inputs, no crash or sanitizer report")):
        t = time.time()
        bad = [x for x in pool.map(f, range(base, base + n)) if x]
        check(not bad, "%d %s (seed %d, %.1f s)" % (n, what, base, time.time() - t), bad[:3])

leaks = [os.path.join(d, f) for d, _, fs in os.walk(T) for f in fs
         if not f.startswith("hook") and SECRET.encode() in open(os.path.join(d, f), "rb").read()]
check(not leaks, "no prompt, message or tool input anywhere on disk", leaks)

# MARK: Cost

def median_ms(argv, stdin, n=300):
    times = []
    for _ in range(n):
        fd = os.open(stdin, os.O_RDONLY); t = time.perf_counter()
        pid = os.posix_spawn(argv[0], argv, ENV, file_actions=[(os.POSIX_SPAWN_DUP2, fd, 0)])
        os.waitpid(pid, 0); times.append(time.perf_counter() - t); os.close(fd)
    return sorted(times)[n // 2] * 1000
for name, size in (("small", 500), ("large", 10**6)):
    with open(T + "/" + name, "w") as f: json.dump({"session_id": "a", "cwd": "/w", "hook_event_name": "Stop", "prompt": "x" * size}, f)
argv = [HOOK, "claude", new_root()]
print("\nmedian of 300 runs: %.2f ms (1 MB payload %.2f ms, /usr/bin/true %.2f ms); %d bytes" % (
    median_ms(argv, T + "/small"), median_ms(argv, T + "/large"), median_ms(["/usr/bin/true"], T + "/small"), os.path.getsize(HOOK)))
print("%d ok, %d failed" % (counts[True], counts[False]))
sys.exit(counts[False] > 0)
PY
