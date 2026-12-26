#!/usr/bin/env python3
"""Spot-check every file:line in a reviewer's findings JSON.

Used by the cross-review skill, code-reviewer, and code-reviewer-gemini.
Installed path: ~/.agents/skills/cross-review/scripts/spot-check.py

Usage: python3 -I spot-check.py --findings <findings.json> --pack <pack dir>

The repo and the merge-base come from <pack dir>/meta.txt (written by build-pack.sh).
File and line values are read here, in Python, so no value from a reviewer ever reaches a shell.

For each finding it prints one status line, then evidence_type, problem, and evidence,
then the lines around the cited line. Status values:
  in range                         the file exists and the line is between 1 and its length
  deleted file (checked at base)   the diff deletes the file; the line was checked at the merge-base
  UNVERIFIED REFERENCE (<reason>)  outside the repo, file not found, line not an integer, or out of range
It adds the tag "UNVERIFIED REFERENCE" to each mismatch, removes that tag from a finding whose
reference now checks out, turns a null or missing "tags" into [], and writes the JSON file back.
It never adds or removes any other tag. Exit 0 when the file was checked, 2 when the input is unusable.
"""
import argparse
import json
import os
import subprocess
import sys

TAG = "UNVERIFIED REFERENCE"
EVIDENCE_MAX = 600


def read_meta(pack):
    meta = {}
    with open(os.path.join(pack, "meta.txt"), encoding="utf-8") as handle:
        for raw in handle:
            key, sep, value = raw.rstrip("\n").partition("=")
            if sep:
                meta[key] = value
    return meta


def base_lines(repo, base, rel):
    """Lines of <rel> at commit <base>, or None when it did not exist there."""
    # Not "git show <base>:<path>": for some odd paths it exits 0 with no output.
    # ls-tree with literal pathspecs finds the exact path; cat-file reads that blob.
    if not base:
        return None
    listing = subprocess.run(["git", "--literal-pathspecs", "-C", repo, "ls-tree", "-z", base, "--", rel],
                             capture_output=True, check=False)
    if listing.returncode != 0:
        return None
    for entry in listing.stdout.split(b"\0"):
        info, _, path = entry.partition(b"\t")
        fields = info.split()
        if len(fields) == 3 and fields[1] == b"blob" and path.decode("utf-8", "replace") == rel:
            blob = subprocess.run(["git", "-C", repo, "cat-file", "blob", fields[2].decode()],
                                  capture_output=True, check=False)
            if blob.returncode == 0:
                return blob.stdout.decode("utf-8", errors="replace").splitlines()
    return None


def check(finding, repo, base):
    """Return (status, lines). lines is the file content used for the excerpt, or []."""
    name, line = str(finding.get("file") or ""), finding.get("line")
    if not name or "\0" in name:
        return "%s (no usable file path)" % TAG, []
    full = os.path.realpath(name if os.path.isabs(name) else os.path.join(repo, name))
    if os.path.commonpath([repo, full]) != repo:
        return "%s (outside the repo)" % TAG, []
    if os.path.isfile(full):
        with open(full, encoding="utf-8", errors="replace") as handle:
            lines, status = handle.read().splitlines(), "in range"
    else:
        lines = base_lines(repo, base, os.path.relpath(full, repo))
        if lines is None:
            return "%s (file not found)" % TAG, []
        status = "deleted file (checked at base)"
    if type(line) is not int:
        return "%s (line is not an integer)" % TAG, []
    if not 1 <= line <= len(lines):
        return "%s (line out of range, file has %d lines)" % (TAG, len(lines)), []
    return status, lines


def one_line(value):
    text = str(value if value is not None else "")
    if len(text) > EVIDENCE_MAX:
        text = text[:EVIDENCE_MAX] + " ..."
    return text.replace("\n", "\n            ")


def main():
    parser = argparse.ArgumentParser(description="Spot-check file:line references in a findings JSON.")
    parser.add_argument("--findings", required=True)
    parser.add_argument("--pack", required=True)
    args = parser.parse_args()
    try:
        meta = read_meta(args.pack)
        with open(args.findings, encoding="utf-8") as handle:
            data = json.load(handle)
    except (OSError, ValueError) as error:
        print("spot-check: cannot read input: %s" % error, file=sys.stderr)
        return 2
    findings = data.get("findings") if isinstance(data, dict) else None
    if not isinstance(findings, list) or not meta.get("repo"):
        print("spot-check: no findings list, or no repo= in meta.txt", file=sys.stderr)
        return 2
    repo, base = os.path.realpath(meta["repo"]), meta.get("base", "")
    counts = {"checked": 0, "unverified": 0, "deleted": 0}
    for finding in findings:
        if not isinstance(finding, dict):
            continue
        if not isinstance(finding.get("tags"), list):
            finding["tags"] = []
        status, lines = check(finding, repo, base)
        counts["checked"] += 1
        if status.startswith(TAG):
            counts["unverified"] += 1
            if TAG not in finding["tags"]:
                finding["tags"].append(TAG)
        else:
            # The reference checks out now: drop a tag left by an earlier run. Other tags stay.
            finding["tags"] = [tag for tag in finding["tags"] if tag != TAG]
            if status.startswith("deleted"):
                counts["deleted"] += 1
        print("== %s %s:%s %s" % (finding.get("id", "?"), finding.get("file"), finding.get("line"), status))
        print("   evidence_type: %s" % one_line(finding.get("evidence_type")))
        print("   problem:  %s" % one_line(finding.get("problem")))
        print("   evidence: %s" % one_line(finding.get("evidence")))
        if lines:
            line = finding["line"]
            for number in range(max(1, line - 2), min(len(lines), line + 2) + 1):
                print("%6d  %s" % (number, lines[number - 1]))
    temp = args.findings + ".tmp"
    with open(temp, "w", encoding="utf-8") as handle:
        json.dump(data, handle, indent=2)
    os.replace(temp, args.findings)
    print("spot-check: %(checked)d checked, %(unverified)d unverified, %(deleted)d on deleted files" % counts)
    return 0


if __name__ == "__main__":
    sys.exit(main())
