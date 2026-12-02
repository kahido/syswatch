#!/usr/bin/env python3
"""List what Prometheus collects: every metric per scrape job, with type, help,
series count and label values. Used to design the Grafana dashboards.

Run on quincy (only the Python 3 standard library is needed):
    python3 metrics-inventory.py                    # writes ./metrics-inventory/
    python3 metrics-inventory.py --url http://127.0.0.1:9090 --out DIR

Output: one <job>.md per scrape job, plus _other.md for series without a job
label (ALERTS, ...) and _targets.md. Serial numbers and WWNs are replaced by
"<redacted>" unless --no-redact is given. The output is in .gitignore.
"""
import argparse
import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request
from collections import defaultdict

REDACT = re.compile(r'serial|wwn', re.IGNORECASE)
MAX_VALUES = 40  # label values listed per label (SMART has ~20 attributes)


def api(base, path, **params):
    url = f'{base}/api/v1/{path}'
    if params:
        url += '?' + urllib.parse.urlencode(params, doseq=True)
    with urllib.request.urlopen(url, timeout=60) as resp:
        body = json.load(resp)
    if body.get('status') != 'success':
        sys.exit(f'{url}: {body}')
    return body['data']


def md_escape(text):
    return str(text).replace('|', '\\|').replace('\n', ' ')


def write_series(path, title, series, metadata, redact):
    by_metric = defaultdict(list)
    for s in series:
        by_metric[s['__name__']].append(s)
    with open(path, 'w') as f:
        f.write(f'# {title}\n\n{len(by_metric)} metrics, {len(series)} series.\n\n')
        f.write('| Metric | Type | Series | Labels (values) | Help |\n|---|---|---|---|---|\n')
        for name in sorted(by_metric):
            rows = by_metric[name]
            labels = defaultdict(set)
            for s in rows:
                for k, v in s.items():
                    if k in ('__name__', 'job', 'instance', 'host', 'role'):
                        continue
                    labels[k].add('<redacted>' if redact and REDACT.search(k) else v)
            parts = []
            for k in sorted(labels):
                vals = sorted(labels[k])
                more = f', ... (+{len(vals) - MAX_VALUES})' if len(vals) > MAX_VALUES else ''
                parts.append(f'{k}={{{", ".join(vals[:MAX_VALUES])}{more}}}')
            meta = metadata.get(name) or metadata.get(re.sub(r'_(bucket|sum|count|total|created)$', '', name), {})
            f.write(f'| `{name}` | {meta.get("type", "")} | {len(rows)} | '
                    f'{md_escape("; ".join(parts))} | {md_escape(meta.get("help", ""))} |\n')


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--url', default='http://127.0.0.1:9090', help='Prometheus URL')
    ap.add_argument('--out', default='metrics-inventory', help='output directory')
    ap.add_argument('--no-redact', action='store_true', help='keep serial numbers and WWNs')
    args = ap.parse_args()
    base = args.url.rstrip('/')
    os.makedirs(args.out, exist_ok=True)
    start = str(time.time() - 600)  # series seen in the last 10 minutes

    targets = api(base, 'targets', state='active')['activeTargets']
    jobs = sorted({t['labels']['job'] for t in targets})
    with open(os.path.join(args.out, '_targets.md'), 'w') as f:
        f.write('# Targets\n\n| Job | Instance | Health | Last error |\n|---|---|---|---|\n')
        for t in sorted(targets, key=lambda t: t['labels']['job']):
            f.write(f'| {t["labels"]["job"]} | {t["labels"].get("instance", "")} | {t["health"]} | '
                    f'{md_escape(t.get("lastError", ""))} |\n')

    for job in jobs:
        metadata = {}
        for m in api(base, 'targets/metadata', match_target=f'{{job="{job}"}}'):
            metadata[m['metric']] = m
        series = api(base, 'series', **{'match[]': f'{{job="{job}"}}', 'start': start})
        write_series(os.path.join(args.out, f'{job}.md'), f'Job {job}', series, metadata, not args.no_redact)
        print(f'{job}: {len(series)} series')

    other = api(base, 'series', **{'match[]': '{__name__=~".+",job=""}', 'start': start})
    write_series(os.path.join(args.out, '_other.md'), 'Series without a job label (rules, ALERTS)',
                 other, {}, not args.no_redact)
    print(f'without job: {len(other)} series\nwritten to {args.out}/')


if __name__ == '__main__':
    main()
