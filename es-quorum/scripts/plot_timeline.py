#!/usr/bin/env python3
"""Turn a watcher CSV (out/watch-*.csv) into an SVG timeline.

One lane per worker ("machine"). Each lane is coloured by the node that the
Elasticsearch node on that worker believes is the master, with the term
written inside the segment. Paused, stopped, unanswered and cut-off periods
are drawn with neutral textures and labels, so colour never carries meaning
on its own.

Standard library only.

Usage:
  plot_timeline.py out/watch-20261219-120000.csv -o out/timeline.svg
      [--theme light|dark] [--title "..."] [--from HH:MM:SS] [--to HH:MM:SS]
      [--event "HH:MM:SS=label" ...]
"""

import argparse
import csv
import html
import sys
from collections import OrderedDict

# Categorical slots in fixed order. In a timeline any two nodes can sit side
# by side, so the set must pass on all pairs: only three hues do (checked in
# light on #ffffff and dark on #121212). A fourth node and beyond fold into a
# neutral "other" fill; its name is always written in the segment.
THEMES = {
    "light": {
        "surface": "#ffffff",
        "ink": "#191919",
        "ink2": "#666666",
        "grid": "#e7e7e7",
        "axis": "#c2c2c2",
        "neutral": "#efefef",
        "series": ["#257de0", "#f47230", "#00b894"],
        "other": "#666666",
    },
    "dark": {
        "surface": "#121212",
        "ink": "#efefef",
        "ink2": "#9c9c9c",
        "grid": "#303030",
        "axis": "#474747",
        "neutral": "#383838",
        "series": ["#338ced", "#e76624", "#00a888"],
        "other": "#7a7a7a",
    },
}

FONT = 'system-ui, -apple-system, "Segoe UI", Roboto, sans-serif'
PREFIX = "es-quorum-"


def secs(hms):
    h, m, s = (int(x) for x in hms.split(":"))
    return h * 3600 + m * 60 + s


def short(name):
    name = name or ""
    for p in (PREFIX + "es-", PREFIX):
        if name.startswith(p):
            return name[len(p):]
    return name


def load(path, t_from, t_to):
    """Return (lanes, t0, t1): lanes maps worker -> list of samples."""
    lanes = OrderedDict()
    day = 0
    last = None
    with open(path, newline="") as f:
        for row in csv.DictReader(f):
            t = secs(row["time"]) + day
            if last is not None and t < last - 43200:  # crossed midnight
                day += 86400
                t += 86400
            last = t
            if t_from is not None and t < t_from:
                continue
            if t_to is not None and t > t_to:
                continue
            lanes.setdefault(row["worker"], []).append((t, row))
    if not lanes:
        sys.exit("No samples in the selected time range.")
    times = [t for samples in lanes.values() for t, _ in samples]
    return lanes, min(times), max(times) + 1


def state_of(row):
    """Classify one sample: (kind, master, term)."""
    c = row["container"]
    if c == "paused":
        return ("paused", None, None)
    if c != "running":
        return ("stopped", None, None)
    if not row["pod"]:
        return ("idle", None, None)
    if not row["term"]:
        return ("noanswer", None, None)
    if row["master"] in ("", "none"):
        return ("nomaster", None, row["term"])
    return ("master", short(row["master"]), row["term"])


def segments(samples, t_end):
    """Merge consecutive samples with the same state into segments."""
    segs = []
    for i, (t, row) in enumerate(samples):
        nxt = samples[i + 1][0] if i + 1 < len(samples) else t_end
        st = state_of(row)
        if segs and segs[-1]["state"] == st and segs[-1]["end"] >= t:
            segs[-1]["end"] = nxt
        else:
            segs.append({"state": st, "start": t, "end": nxt})
    return segs


def cutoffs(samples, t_end):
    spans = []
    for i, (t, row) in enumerate(samples):
        nxt = samples[i + 1][0] if i + 1 < len(samples) else t_end
        if row["network"] == "no":
            if spans and spans[-1][1] >= t:
                spans[-1][1] = nxt
            else:
                spans.append([t, nxt])
    return spans


def nice_step(span, px):
    for step in (1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600):
        if px * step / span >= 70:
            return step
    return 3600


def esc(s):
    return html.escape(str(s), quote=True)


def render(lanes, t0, t1, theme, title, events):
    th = THEMES[theme]
    W = 1000
    left, right = 150, 20
    lane_h, lane_gap = 30, 22
    top = 56 + (24 if title else 0) + (18 if events else 0)
    plot_w = W - left - right
    span = max(t1 - t0, 1)
    x = lambda t: left + (t - t0) * plot_w / span  # noqa: E731

    # Colour follows the node: assign slots by node name, in sorted order.
    nodes = sorted({short(r["pod"]) for s in lanes.values() for _, r in s if r["pod"]}
                   | {short(r["master"]) for s in lanes.values() for _, r in s
                      if r["master"] not in ("", "none")})
    def fill_of(node):
        i = nodes.index(node) if node in nodes else len(th["series"])
        return th["series"][i] if i < len(th["series"]) else th["other"]

    # Legend: only the things that appear; wrap onto more lines if needed.
    kinds = {seg["state"][0] for s in lanes.values() for seg in segments(s, t1)}
    masters = sorted({seg["state"][1] for s in lanes.values() for seg in segments(s, t1)
                      if seg["state"][0] == "master"})
    items = [(178, lambda lx, y: f'<text x="{lx}" y="{y + 9}" fill="{th["ink2"]}">Master, as seen by each node:</text>')]

    def swatch(label, shape):
        return (30 + 7 * len(label),
                lambda lx, y: shape(lx, y) + f'<text x="{lx + 17}" y="{y + 10}" fill="{th["ink"]}">{esc(label)}</text>')

    for m in masters:
        items.append(swatch(m, lambda lx, y, m=m: f'<rect x="{lx}" y="{y}" width="12" height="12" rx="3" fill="{fill_of(m)}"/>'))
    shapes = {
        "nomaster": ("no master", lambda lx, y: f'<rect x="{lx}" y="{y}" width="12" height="12" rx="3" fill="{th["neutral"]}" stroke="{th["axis"]}"/>'),
        "paused": ("paused", lambda lx, y: f'<rect x="{lx}" y="{y}" width="12" height="12" rx="3" fill="url(#hatch-paused)"/>'),
        "stopped": ("stopped", lambda lx, y: f'<rect x="{lx + 0.5}" y="{y + 0.5}" width="11" height="11" rx="3" fill="none" stroke="{th["ink2"]}" stroke-dasharray="3 2"/>'),
        "noanswer": ("no answer", lambda lx, y: f'<rect x="{lx}" y="{y}" width="12" height="12" rx="3" fill="url(#hatch-noanswer)"/>'),
    }
    for k in ("nomaster", "paused", "stopped", "noanswer"):
        if k in kinds:
            items.append(swatch(*shapes[k]))
    if any(cutoffs(s, t1) for s in lanes.values()):
        items.append((190, lambda lx, y: f'<rect x="{lx}" y="{y + 4}" width="14" height="4" rx="2" fill="{th["ink"]}"/>'
                                         f'<text x="{lx + 19}" y="{y + 10}" fill="{th["ink"]}">cut off from the network</text>'))
    legend_lines, cur, lx, ly = [], [], left, 0
    for w, draw in items:
        if cur and lx + w > W - right:
            legend_lines.append((ly, cur))
            cur, lx, ly = [], left + 178, ly + 20
        cur.append((lx, draw))
        lx += w
    legend_lines.append((ly, cur))
    top += ly

    out = []
    a = out.append
    n_lanes = len(lanes)
    plot_bottom = top + n_lanes * (lane_h + lane_gap)
    H = plot_bottom + 70
    a(f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" '
      f'viewBox="0 0 {W} {H}" font-family=\'{FONT}\' font-size="12">')
    a(f'<title>{esc(title or "Master elections timeline")}</title>')
    a("<defs>")
    for name, angle in (("hatch-paused", 45), ("hatch-noanswer", 135)):
        a(f'<pattern id="{name}" width="6" height="6" patternUnits="userSpaceOnUse" '
          f'patternTransform="rotate({angle})"><rect width="6" height="6" fill="{th["surface"]}"/>'
          f'<line x1="0" y1="0" x2="0" y2="6" stroke="{th["ink2"]}" stroke-width="1.5"/></pattern>')
    a("</defs>")
    a(f'<rect width="{W}" height="{H}" fill="{th["surface"]}"/>')

    y = 22
    if title:
        a(f'<text x="{left}" y="{y}" font-size="15" font-weight="600" fill="{th["ink"]}">{esc(title)}</text>')
        y += 24

    # Legend: laid out above, wrapped to fit.
    for line_y_off, items in legend_lines:
        for lx, draw in items:
            a(draw(lx, y + line_y_off))

    # Time grid.
    step = nice_step(span, plot_w)
    first = -(-0 // step) * step
    for s in range(first, int(span) + 1, step):
        gx = x(t0 + s)
        a(f'<line x1="{gx:.1f}" y1="{top - 6}" x2="{gx:.1f}" y2="{plot_bottom}" stroke="{th["grid"]}"/>')
        a(f'<text x="{gx:.1f}" y="{plot_bottom + 16}" text-anchor="middle" fill="{th["ink2"]}" '
          f'style="font-variant-numeric: tabular-nums">{s}s</text>')
    a(f'<line x1="{left}" y1="{plot_bottom}" x2="{left + plot_w}" y2="{plot_bottom}" stroke="{th["axis"]}"/>')
    a(f'<text x="{left + plot_w}" y="{plot_bottom + 34}" text-anchor="end" fill="{th["ink2"]}">'
      f'seconds since {esc(hms(t0))}</text>')

    # Lanes.
    for i, (worker, samples) in enumerate(lanes.items()):
        ly = top + i * (lane_h + lane_gap)
        pods = [short(r["pod"]) for _, r in samples if r["pod"]]
        a(f'<text x="{left - 12}" y="{ly + 13}" text-anchor="end" fill="{th["ink"]}" font-weight="600">{esc(short(worker))}</text>')
        if pods:
            a(f'<text x="{left - 12}" y="{ly + 27}" text-anchor="end" fill="{th["ink2"]}">{esc(pods[-1])}</text>')
        for seg in segments(samples, t1):
            kind, master, term = seg["state"]
            if kind == "idle":
                continue
            sx, ex = x(seg["start"]) + 1, x(seg["end"]) - 1  # 2px gap between fills
            w = max(ex - sx, 1.5)
            tip = f'{short(worker)} {hms(seg["start"])}–{hms(seg["end"])}: '
            label, ink = "", th["ink"]
            if kind == "master":
                fill = fill_of(master)
                ink = "#ffffff"
                label = f"{master} · t{term}"
                tip += f"master {master}, term {term}"
                a(f'<rect x="{sx:.1f}" y="{ly}" width="{w:.1f}" height="{lane_h}" rx="4" fill="{fill}"><title>{esc(tip)}</title></rect>')
            elif kind == "nomaster":
                label = f"no master · t{term}"
                tip += f"no master, term {term}"
                a(f'<rect x="{sx:.1f}" y="{ly}" width="{w:.1f}" height="{lane_h}" rx="4" fill="{th["neutral"]}"><title>{esc(tip)}</title></rect>')
            elif kind == "stopped":
                label = "stopped"
                tip += "stopped"
                a(f'<rect x="{sx + 0.5:.1f}" y="{ly + 0.5}" width="{max(w - 1, 1):.1f}" height="{lane_h - 1}" rx="4" '
                  f'fill="none" stroke="{th["ink2"]}" stroke-dasharray="4 3"><title>{esc(tip)}</title></rect>')
            else:  # paused / noanswer
                label = "paused" if kind == "paused" else "no answer"
                tip += label
                a(f'<rect x="{sx:.1f}" y="{ly}" width="{w:.1f}" height="{lane_h}" rx="4" fill="url(#hatch-{kind})"><title>{esc(tip)}</title></rect>')
            if label and w >= 7 * len(label) + 12:
                bg = ""
                if kind in ("paused", "noanswer"):
                    tw = 7 * len(label) + 8
                    bg = (f'<rect x="{sx + 4:.1f}" y="{ly + lane_h / 2 - 9}" width="{tw}" height="18" rx="3" '
                          f'fill="{th["surface"]}"/>')
                a(f'{bg}<text x="{sx + 8:.1f}" y="{ly + lane_h / 2 + 4}" fill="{ink}">{esc(label)}</text>')
        for cs, ce in cutoffs(samples, t1):
            a(f'<rect x="{x(cs) + 1:.1f}" y="{ly + lane_h + 4}" width="{max(x(ce) - x(cs) - 2, 2):.1f}" '
              f'height="4" rx="2" fill="{th["ink"]}"><title>cut off from the network</title></rect>')

    # Experiment markers.
    for t, label in events:
        if not (t0 <= t <= t1):
            continue
        ex_ = x(t)
        a(f'<line x1="{ex_:.1f}" y1="{top - 10}" x2="{ex_:.1f}" y2="{plot_bottom}" stroke="{th["ink"]}" '
          f'stroke-width="1.5" stroke-dasharray="4 3"/>')
        a(f'<text x="{ex_ + 4:.1f}" y="{top - 12}" fill="{th["ink"]}" font-weight="600">{esc(label)}</text>')

    a("</svg>")
    return "\n".join(out)


def hms(t):
    t = int(t) % 86400
    return f"{t // 3600:02d}:{t % 3600 // 60:02d}:{t % 60:02d}"


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("csv")
    p.add_argument("-o", "--output", default="-")
    p.add_argument("--theme", choices=THEMES, default="light")
    p.add_argument("--title", default="")
    p.add_argument("--from", dest="t_from")
    p.add_argument("--to", dest="t_to")
    p.add_argument("--event", action="append", default=[], help='marker, "HH:MM:SS=label"')
    args = p.parse_args()

    t_from = secs(args.t_from) if args.t_from else None
    t_to = secs(args.t_to) if args.t_to else None
    lanes, t0, t1 = load(args.csv, t_from, t_to)
    # Drop workers that never ran Elasticsearch in this window.
    lanes = OrderedDict((w, smp) for w, smp in lanes.items() if any(r["pod"] for _, r in smp))
    events = []
    for e in args.event:
        when, _, label = e.partition("=")
        events.append((secs(when), label))
    svg = render(lanes, t0, t1, args.theme, args.title, events)
    if args.output == "-":
        sys.stdout.write(svg)
    else:
        with open(args.output, "w") as f:
            f.write(svg)
        print(f"Wrote {args.output}")


if __name__ == "__main__":
    main()
