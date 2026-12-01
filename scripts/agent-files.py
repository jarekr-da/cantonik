#!/usr/bin/env python3
"""Helper for the agent-file sync scripts (list + plan). Python 3 stdlib only, so the same file runs on
the host and, piped over `sbx exec -i <sb> python3 - list ...`, inside a sandbox.

  list --files-root A --agents-root B --skills-root C --bin-root D --bin-names n1,n2
      Prints `#now<TAB>epoch`, then `rel<TAB>mtime<TAB>sha256` for every synced file. Synced set (rel paths
      use the ~/.claude layout): CLAUDE.md, statusline.sh under A; agents/** under B; skills/** under C;
      bin/<name> for the given names only, under D (claude/bin on the host, ~/.local/bin in the sandbox).
  plan --host H.tsv --sandbox S.tsv --mode pull|push|sync [--force] [--tolerance N] --repo DIR
      Prints `action<TAB>rel<TAB>reason`. action: push | pull | same | skip | conflict | ignore.
"""
import argparse, hashlib, os, subprocess, sys, time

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
    a = ap.parse_args()
    {"list": cmd_list, "plan": cmd_plan}[a.cmd](a)


main()
