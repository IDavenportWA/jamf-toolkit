#!/usr/bin/env python3
"""ash-report: what the A.S.H. issue log says about your fleet.

Reads issue-log lines (issues.jsonl from Macs, or what IssueWebhookURL
collected) and prints, per problem: how often it happened, how often it was
fixed, which fix worked first, and how often it escalated. Then each fix
step's success rate, what nothing fixed, and typed problems that matched no
topic (words to add to the catalog).

  ash-report.py issues.jsonl [more.jsonl ...] [--since 2026-12-01] [--markdown | --json]
  cat *.jsonl | ash-report.py -

Each line is one run or one user report, so an app that stays broken for
several daily runs counts once per run. "Escalated" is a run that sent IT a
message (Get help, or an automatic escalation).

Python 3.8+, standard library only. Bad lines are skipped and counted.
"""
import argparse
import collections
import json
import statistics
import sys

TOPICS = {
    "WontOpen": "won't open", "Slow": "slow or freezing", "SignIn": "can't sign in",
    "CamMic": "camera or mic", "Screen": "screen sharing", "NeedsUpdate": "needs an update",
    "Sound": "no camera or sound", "Network": "network or VPN", "Printing": "printing stuck",
    "MacPrivacy": "privacy settings", "MagicReboot": "slow Mac (Magic reboot)",
}
TRIED = {"fixed", "no_change", "failed"}       # a step that actually ran
UNFIXED = {"still_broken", "escalated"}


def problem(issue):
    """One label per kind of problem: the app and the topic, else the symptom."""
    app = issue.get("app") or "?"
    topic = issue.get("topic") or ""
    if topic:
        what = TOPICS.get(topic, topic)
    else:   # a typed problem or a check label: same words, same problem
        what = " ".join((issue.get("symptom") or "unknown").lower().split())
    return f"{app}: {what}"


TEXT_FIELDS = ("ts", "source", "app", "symptom", "typed", "topic", "outcome", "resolvedBy", "device")


def well_formed(issue):
    """An issue-log line, with the types the report relies on."""
    if not isinstance(issue, dict) or issue.get("v") != 1:
        return False
    if any(not isinstance(issue.get(k, ""), str) for k in TEXT_FIELDS):
        return False
    if not isinstance(issue.get("offline", False), bool) or not isinstance(issue.get("secs", 0), int):
        return False
    steps = issue.get("steps", [])
    return isinstance(steps, list) and all(
        isinstance(st, dict) and isinstance(st.get("step", ""), str) and isinstance(st.get("result", ""), str)
        for st in steps)


def load(paths, since):
    issues, bad = [], 0
    for path in paths:
        handle = sys.stdin if path == "-" else open(path, encoding="utf-8")
        with handle:
            for line in handle:
                line = line.strip()
                if not line:
                    continue
                try:
                    issue = json.loads(line)
                except ValueError:
                    bad += 1
                    continue
                if not well_formed(issue):
                    bad += 1
                    continue
                if since and issue.get("ts", "") < since:
                    continue
                issues.append(issue)
    return issues, bad


def pct(n, total):
    return f"{round(100 * n / total)}%" if total else "-"


def build(issues):
    groups = collections.defaultdict(list)
    for issue in issues:
        groups[problem(issue)].append(issue)

    problems = []
    for name, rows in groups.items():
        fixed = [r for r in rows if r.get("outcome") == "fixed"]
        first = collections.Counter(r.get("resolvedBy") or "?" for r in fixed).most_common(1)
        secs = [r["secs"] for r in rows if isinstance(r.get("secs"), int)]
        problems.append({
            "problem": name,
            "seen": len(rows),
            "macs": len({r.get("device") for r in rows if r.get("device")}),
            "fixed": len(fixed),
            "escalated": sum(r.get("outcome") == "escalated" for r in rows),
            "unfixed": sum(r.get("outcome") in UNFIXED for r in rows),
            "offline": sum(r.get("offline") is True for r in rows),
            "fixed_first_by": f"{first[0][0]} ({first[0][1]}/{len(fixed)})" if first else "-",
            "median_secs": int(statistics.median(secs)) if secs else None,
        })
    problems.sort(key=lambda p: (-p["seen"], p["problem"]))

    steps = collections.defaultdict(lambda: collections.Counter())
    for issue in issues:
        for step in issue.get("steps") or []:
            result = step.get("result")
            if result in TRIED:
                key = (issue.get("app") or "?", step.get("step") or "?")
                steps[key]["tries"] += 1
                steps[key]["fixed"] += result == "fixed"
    step_rows = [{"app": a, "step": s, "tries": c["tries"], "fixed": c["fixed"]}
                 for (a, s), c in steps.items()]
    step_rows.sort(key=lambda r: (r["app"], -r["fixed"] / r["tries"], -r["tries"], r["step"]))

    typed = collections.Counter(
        " ".join(issue["typed"].lower().split()) for issue in issues
        if issue.get("typed") and not issue.get("topic"))

    days = sorted(i.get("ts", "")[:10] for i in issues if i.get("ts"))
    return {
        "issues": len(issues),
        "macs": len({i.get("device") for i in issues if i.get("device")}),
        "from": days[0] if days else None,
        "to": days[-1] if days else None,
        "fixed": sum(i.get("outcome") == "fixed" for i in issues),
        "escalated": sum(i.get("outcome") == "escalated" for i in issues),
        "problems": problems,
        "steps": step_rows,
        "nothing_fixed": [p for p in sorted(problems, key=lambda p: -p["unfixed"]) if p["unfixed"]][:5],
        "unmatched_typed": typed.most_common(10),
    }


def table(headers, rows, markdown):
    if markdown:
        out = ["| " + " | ".join(headers) + " |", "|" + "|".join("---" for _ in headers) + "|"]
        out += ["| " + " | ".join(str(c) for c in row) + " |" for row in rows]
        return "\n".join(out)
    widths = [max(len(str(x)) for x in col) for col in zip(headers, *rows)]
    fmt = "  ".join("{:<%d}" % w if i == 0 else "{:>%d}" % w for i, w in enumerate(widths))
    return "\n".join(fmt.format(*[str(c) for c in row]) for row in [headers, *rows])


def render(r, markdown):
    h = "## " if markdown else ""
    out = [f"{'# ' if markdown else ''}A.S.H. fix report",
           f"{r['issues']} issues from {r['macs']} Macs, {r['from']} to {r['to']}: "
           f"{pct(r['fixed'], r['issues'])} fixed, {pct(r['escalated'], r['issues'])} escalated", ""]

    out += [f"{h}Problems", table(
        ["Problem", "Seen", "Macs", "Fixed", "Escalated", "Offline", "Usual fix", "Median secs"],
        [[p["problem"], p["seen"], p["macs"], pct(p["fixed"], p["seen"]), pct(p["escalated"], p["seen"]),
          p["offline"], p["fixed_first_by"], "-" if p["median_secs"] is None else p["median_secs"]]
         for p in r["problems"]], markdown), ""]

    out += [f"{h}Fix steps, by how often they worked", table(
        ["App", "Step", "Tried", "Fixed", "Rate"],
        [[s["app"], s["step"], s["tries"], s["fixed"], pct(s["fixed"], s["tries"])] for s in r["steps"]],
        markdown), ""]

    out.append(f"{h}Still broken after every fix (what to automate next)")
    out += [f"- {p['problem']}: {p['unfixed']} of {p['seen']}" for p in r["nothing_fixed"]] or ["- none"]
    out += ["", f"{h}Typed problems that matched no topic (add to the catalog)"]
    out += [f"- \"{text}\" x{n}" for text, n in r["unmatched_typed"]] or ["- none"]
    return "\n".join(out)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("files", nargs="+", help="issues.jsonl files, or - for stdin")
    ap.add_argument("--since", metavar="YYYY-MM-DD", help="only issues from this day on")
    fmt = ap.add_mutually_exclusive_group()
    fmt.add_argument("--markdown", action="store_true", help="Markdown tables")
    fmt.add_argument("--json", action="store_true", help="the numbers as JSON")
    args = ap.parse_args(argv)

    issues, bad = load(args.files, args.since)
    if bad:
        print(f"ash-report: skipped {bad} line(s) that aren't issue-log lines", file=sys.stderr)
    if not issues:
        print("ash-report: no issues to report", file=sys.stderr)
        return 1
    report = build(issues)
    print(json.dumps(report, indent=2) if args.json else render(report, args.markdown))
    return 0


if __name__ == "__main__":
    sys.exit(main())
