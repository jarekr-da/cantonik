#!/usr/bin/env python3
"""Helper for the agent-file sync scripts (list + plan). Python 3 stdlib only, so the same file runs on
the host and, piped over `sbx exec -i <sb> python3 - list ...`, inside a sandbox.

  list --files-root A --agents-root B --skills-root C --bin-root D --bin-names n1,n2
      Prints `#now<TAB>epoch`, then `rel<TAB>mtime<TAB>sha256` for every synced file. Synced set (rel paths
      use the ~/.claude layout): CLAUDE.md, statusline.sh under A; agents/** under B; skills/** under C;
      bin/<name> for the given names only, under D (claude/bin on the host, ~/.local/bin in the sandbox).
  mcp-get [--file ~/.claude.json]
      Prints the user-scope `mcpServers` as normalized JSON ($HOME -> ${HOME}). Runs on both sides.
  mcp-plan --host H.json --sandbox S.json --mode M [--force] --repo DIR [--file claude/mcp-servers.json]
      Prints `action<TAB>name<TAB>reason` (push | pull | same | conflict | skip | ignore) for MCP servers.
  mcp-emit --host H.json --names a,b --home DIR   Prints `name<TAB>json` per server, ${HOME} expanded for DIR.
  mcp-apply-pull --repo-file F --sandbox S.json --names a,b   Writes those servers into the repo file.
  plan --host H.tsv --sandbox S.tsv --mode pull|push|sync [--force] [--tolerance N] --repo DIR
      Prints `action<TAB>rel<TAB>reason`. action: push | pull | same | skip | conflict | ignore.
"""
import argparse, hashlib, json, os, re, subprocess, sys, time

TOP_FILES = ("CLAUDE.md", "statusline.sh")
HOST_PATH = {"CLAUDE.md": "claude/CLAUDE.md", "statusline.sh": "claude/statusline.sh"}  # rel -> repo path


def sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 16), b""):
            h.update(chunk)
    return h.hexdigest()


def cmd_list(a):
    print("#now\t%d" % int(time.time()))
    rows = []
    for n in TOP_FILES:
        p = os.path.join(a.files_root, n)
        if os.path.isfile(p):
            rows.append((n, p))
    for d, root in (("agents", a.agents_root), ("skills", a.skills_root)):
        for dp, dns, fns in os.walk(root):
            dns[:] = [x for x in dns if not x.startswith(".")]
            for fn in fns:
                if fn.startswith(".") or fn.endswith("~"):
                    continue
                p = os.path.join(dp, fn)
                if os.path.isfile(p) and not os.path.islink(p):
                    rows.append((d + "/" + os.path.relpath(p, root).replace(os.sep, "/"), p))
    for n in [x for x in (a.bin_names or "").split(",") if x]:
        p = os.path.join(a.bin_root, n)
        if os.path.isfile(p):
            rows.append(("bin/" + n, p))
    for rel, p in sorted(rows):
        print("%s\t%d\t%s" % (rel, int(os.stat(p).st_mtime), sha(p)))


def read_tsv(path):
    now, ents = None, {}
    for line in open(path):
        line = line.rstrip("\n")
        if not line:
            continue
        f = line.split("\t")
        if f[0] == "#now":
            now = int(f[1])
        else:
            ents[f[0]] = (int(f[1]), f[2])
    return now, ents


def host_dirty(repo, rel):
    p = HOST_PATH.get(rel, "claude/" + rel if rel.startswith("bin/") else rel)
    if rel == REPO_MCP_FILE:
        p = rel
    r = subprocess.run(["git", "-C", repo, "status", "--porcelain", "--", p], capture_output=True, text=True)
    return bool(r.stdout.strip())


def cmd_plan(a):
    hnow, host = read_tsv(a.host)
    snow, sb = read_tsv(a.sandbox)
    skew = (snow - hnow) if None not in (snow, hnow) else 0   # sandbox clock minus host clock
    out = []
    for rel in sorted(set(host) | set(sb)):
        h, s = host.get(rel), sb.get(rel)
        if h and s and h[1] == s[1]:
            out.append(("same", rel, "")); continue
        if h and not s:
            out.append(("push", rel, "new on host") if a.mode != "pull" else ("ignore", rel, "only on host")); continue
        if s and not h:
            out.append(("pull", rel, "new in sandbox") if a.mode != "push" else ("ignore", rel, "only in sandbox")); continue
        d = (s[0] - skew) - h[0]                      # >0: sandbox copy is newer
        if d > a.tolerance:
            want, why = "pull", "sandbox newer by %ds" % d
        elif d < -a.tolerance:
            want, why = "push", "host newer by %ds" % -d
        else:
            want, why = None, "same date, different content"
        if want is None:
            if a.force and a.mode != "sync":
                want, why = a.mode, why + " (--force)"
            elif a.force:
                want, why = "push", why + " (--force: host wins)"
            else:
                out.append(("conflict", rel, why)); continue
        if a.mode != "sync" and want != a.mode:       # would overwrite the newer side
            if not a.force:
                out.append(("skip", rel, why + " — not overwriting; use the %s script or --force" % ("pull" if want == "pull" else "push")))
                continue
            want, why = a.mode, why + " (--force)"
        if want == "pull" and host_dirty(a.repo, rel):
            out.append(("conflict", rel, "host copy has uncommitted git changes (never forced)")); continue
        out.append((want, rel, why))
    for o in out:
        print("\t".join(o))


# ---- MCP servers (user scope, ~/.claude.json "mcpServers" <-> claude/mcp-servers.json) ----------------
PLACEHOLDER = re.compile(r"^\$\{[A-Za-z_][A-Za-z0-9_]*(:-[^}]*)?\}$")
SECRETISH = re.compile(r"(?i)(token|api[-_]?key|secret|passw(or)?d|bearer)[=:]\s*[^\s&$]+")
REPO_MCP_FILE = "claude/mcp-servers.json"


def _walk(v, f):
    if isinstance(v, str):
        return f(v)
    if isinstance(v, list):
        return [_walk(x, f) for x in v]
    if isinstance(v, dict):
        return {k: _walk(x, f) for k, x in v.items()}
    return v


def norm_cfg(cfg, home):
    """Normalize one server config: defaults filled in, home dir -> ${HOME}, so both sides compare equal."""
    c = dict(cfg)
    if "type" not in c:
        c["type"] = "stdio" if "command" in c else "http"
    if c["type"] == "stdio":
        c.setdefault("args", []); c.setdefault("env", {})
    for k in ("headers", "env"):
        if k in c and not c[k]:
            if k == "headers":
                del c[k]
    home = home.rstrip("/")
    def sub(x):
        return re.sub(re.escape(home) + r"(?=/|$)", "${HOME}", x) if home else x
    return _walk(c, sub)


def expand_cfg(cfg, home):
    return _walk(cfg, lambda x: x.replace("${HOME}", home))


def secret_reason(cfg):
    for k in ("env", "headers"):
        for key, val in (cfg.get(k) or {}).items():
            if isinstance(val, str) and val and not PLACEHOLDER.match(val):
                return "literal value in %s.%s — use a ${VAR} placeholder" % (k, key)
    for x in list(cfg.get("args") or []) + [cfg.get("url") or ""]:
        if isinstance(x, str) and SECRETISH.search(x):
            return "looks like a secret in args/url — use a ${VAR} placeholder"
    return None


def load_servers(path):
    try:
        with open(os.path.expanduser(path)) as f:
            return (json.load(f).get("mcpServers") or {})
    except (FileNotFoundError, ValueError):
        return {}


def cmd_mcp_get(a):
    home = os.path.expanduser("~")
    srv = load_servers(a.file)
    print(json.dumps({n: norm_cfg(c, home) for n, c in srv.items()}, sort_keys=True))


def cmd_mcp_plan(a):
    host = json.load(open(a.host)); sb = json.load(open(a.sandbox))
    dirty = host_dirty(a.repo, a.file)
    for name in sorted(set(host) | set(sb)):
        h, s = host.get(name), sb.get(name)
        if h is not None and s is not None:
            if norm_cfg(h, "") == s:
                print("same\t%s\t" % name); continue
            if not a.force:
                print("conflict\t%s\tdiffers between repo and sandbox (MCP entries have no dates; --force: %s wins)" % (name, "sandbox" if a.mode == "pull" else "host")); continue
            if a.mode == "pull":
                print("conflict\t%s\trepo file has uncommitted git changes (never forced)" % name if dirty else "pull\t%s\tdiffers (--force: sandbox wins)" % name)
            else:
                print("push\t%s\tdiffers (--force: host wins)" % name)
        elif h is not None:
            print(("push\t%s\tnew on host" if a.mode != "pull" else "ignore\t%s\tonly on host") % name)
        else:
            if a.mode == "push":
                print("ignore\t%s\tonly in sandbox" % name); continue
            why = secret_reason(s)
            print(("skip\t%s\tnot copied to the repo: " + why) % name if why else "pull\t%s\tnew in sandbox" % name)


def cmd_mcp_emit(a):
    host = json.load(open(a.host))
    for n in [x for x in a.names.split(",") if x]:
        print("%s\t%s" % (n, json.dumps(expand_cfg(host[n], a.home), sort_keys=True)))


def cmd_mcp_apply_pull(a):
    sb = json.load(open(a.sandbox))
    try:
        cur = json.load(open(a.repo_file))
    except (FileNotFoundError, ValueError):
        cur = {}
    for n in [x for x in a.names.split(",") if x]:
        cur[n] = sb[n]
    with open(a.repo_file, "w") as f:
        json.dump(cur, f, indent=2, sort_keys=True); f.write("\n")


def main():
    ap = argparse.ArgumentParser()
    sp = ap.add_subparsers(dest="cmd", required=True)
    l = sp.add_parser("list"); l.add_argument("--files-root", required=True); l.add_argument("--agents-root", required=True); l.add_argument("--skills-root", required=True)
    l.add_argument("--bin-root", required=True); l.add_argument("--bin-names", default="")
    p = sp.add_parser("plan")
    p.add_argument("--host", required=True); p.add_argument("--sandbox", required=True)
    p.add_argument("--mode", choices=("pull", "push", "sync"), required=True)
    p.add_argument("--force", action="store_true"); p.add_argument("--tolerance", type=int, default=2)
    p.add_argument("--repo", required=True)
    g = sp.add_parser("mcp-get"); g.add_argument("--file", default="~/.claude.json")
    mp = sp.add_parser("mcp-plan"); mp.add_argument("--host", required=True); mp.add_argument("--sandbox", required=True)
    mp.add_argument("--mode", choices=("pull", "push", "sync"), required=True); mp.add_argument("--force", action="store_true")
    mp.add_argument("--repo", required=True); mp.add_argument("--file", default=REPO_MCP_FILE)
    me = sp.add_parser("mcp-emit"); me.add_argument("--host", required=True); me.add_argument("--names", required=True); me.add_argument("--home", required=True)
    ma = sp.add_parser("mcp-apply-pull"); ma.add_argument("--repo-file", required=True); ma.add_argument("--sandbox", required=True); ma.add_argument("--names", required=True)
    a = ap.parse_args()
    {"list": cmd_list, "plan": cmd_plan, "mcp-get": cmd_mcp_get, "mcp-plan": cmd_mcp_plan,
     "mcp-emit": cmd_mcp_emit, "mcp-apply-pull": cmd_mcp_apply_pull}[a.cmd](a)


main()
