"""Scoring helpers shared by the offline eval and the end-to-end test."""
from __future__ import annotations
import json
from pathlib import Path

KIT = Path(__file__).resolve().parent.parent
GT = json.load(open(KIT / "footage" / "ground_truth.json"))


def gt_label(clip: str, t: float):
    sec = GT["clips"][clip]["per_second"]
    s = int(t)
    return sec[s] if 0 <= s < len(sec) else None


def prf(tp, fp, fn):
    p = tp / (tp + fp) if tp + fp else float("nan")
    r = tp / (tp + fn) if tp + fn else float("nan")
    f = 2 * p * r / (p + r) if p == p and r == r and p + r else float("nan")
    return round(p, 3), round(r, 3), round(f, 3)


def frame_scores(rows):
    """rows: dicts with clip, t, pred(bool). Ignores unlabeled seconds."""
    tp = fp = fn = tn = 0
    for r in rows:
        g = gt_label(r["clip"], r["t"])
        if g is None:
            continue
        if r["pred"] and g == 1: tp += 1
        elif r["pred"] and g == 0: fp += 1
        elif not r["pred"] and g == 1: fn += 1
        else: tn += 1
    p, rc, f = prf(tp, fp, fn)
    return dict(tp=tp, fp=fp, fn=fn, tn=tn, precision=p, recall=rc, f1=f,
                false_alarm_rate=round(fp / (fp + tn), 3) if fp + tn else None)


def status_scores(rows):
    """rows: clip, t, status in ACTIVE/INACTIVE/UNCERTAIN. ACTIVE = positive call; UNCERTAIN = no call.
    precision = ACTIVE that are right; recall = GT-positive samples called ACTIVE (UNCERTAIN counts as a miss)."""
    c = {"ACTIVE": [0, 0], "INACTIVE": [0, 0], "UNCERTAIN": [0, 0]}   # [gt=1, gt=0]
    for r in rows:
        g = gt_label(r["clip"], r["t"])
        if g is None:
            continue
        c[r["status"]][0 if g == 1 else 1] += 1
    tp, fp = c["ACTIVE"]
    fn = c["INACTIVE"][0] + c["UNCERTAIN"][0]
    p, rc, f = prf(tp, fp, fn)
    n = sum(sum(v) for v in c.values())
    decided = c["ACTIVE"][0] + c["ACTIVE"][1] + c["INACTIVE"][0] + c["INACTIVE"][1]
    inactive_correct = c["INACTIVE"][1]
    return dict(confusion={k: {"gt_wz": v[0], "gt_none": v[1]} for k, v in c.items()},
                precision=p, recall=rc, f1=f, n=n,
                decided_fraction=round(decided / n, 3) if n else None,
                accuracy_when_decided=round((tp + inactive_correct) / decided, 3) if decided else None)


def gt_segments(gap_s=2):
    """Contiguous work-zone runs per clip (unlabeled gaps <= gap_s are bridged)."""
    segs = []
    for clip, v in GT["clips"].items():
        sec = v["per_second"]
        s = None; last_pos = None
        for i, l in enumerate(sec + [0]):
            if l == 1:
                if s is None: s = i
                last_pos = i
            elif l == 0 or (l is None and last_pos is not None and i - last_pos > gap_s):
                if s is not None:
                    segs.append((clip, s, last_pos + 1)); s = None
        if s is not None:
            segs.append((clip, s, last_pos + 1))
    return segs


def event_scores(rows, lag_s=8.0):
    """Event view: a GT work-zone segment counts as detected if any ACTIVE status lands in
    [start, end+lag_s] of the same clip. A false alarm = ACTIVE sample with no GT-positive second
    within the 8 s before it (accounts for the voting lag) in the same clip and that is labeled 0."""
    segs = gt_segments()
    det = 0
    for clip, a, b in segs:
        if any(r["clip"] == clip and r["status"] == "ACTIVE" and a <= r["t"] <= b + lag_s for r in rows):
            det += 1
    fa = 0
    for r in rows:
        if r["status"] != "ACTIVE" or gt_label(r["clip"], r["t"]) != 0:
            continue
        sec = GT["clips"][r["clip"]]["per_second"]
        lo = max(0, int(r["t"] - lag_s))
        if not any(sec[i] == 1 for i in range(lo, int(r["t"]) + 1)):
            fa += 1
    neg_samples = sum(1 for r in rows if gt_label(r["clip"], r["t"]) == 0)
    return dict(segments=len(segs), detected=det, event_recall=round(det / len(segs), 3) if segs else None,
                false_alarm_samples=fa, negative_samples=neg_samples)
