"""Read parenworks-site-metrics/samples.jsonl from stdin, grouped by revision."""
import collections
import datetime
import json
import statistics
import sys


groups = collections.defaultdict(list)
for line in sys.stdin:
    observation = json.loads(line)
    groups[observation['site'], observation.get('revision', 'unknown')].append(observation)

for (site, revision), rows in sorted(groups.items()):
    rows.sort(key=lambda row: row['observed_at'])
    memory = [row['MemoryCurrent'] / 1048576 for row in rows if isinstance(row.get('MemoryCurrent'), int)]
    peaks = [row['MemoryPeak'] / 1048576 for row in rows if isinstance(row.get('MemoryPeak'), int)]
    failed = [row['observed_at'] for row in rows if not row.get('ok')]
    gaps = 0
    seconds = 0.0
    cpu = 0.0
    for prev, curr in zip(rows, rows[1:]):
        delta = (datetime.datetime.fromisoformat(curr['observed_at']) -
                 datetime.datetime.fromisoformat(prev['observed_at'])).total_seconds()
        if delta > 360:
            gaps += 1
            continue
        # Both counters are cumulative and can reset at each service invocation.
        if not curr.get('InvocationID') or prev.get('InvocationID') != curr['InvocationID']:
            continue
        if not all(isinstance(r.get('CPUUsageNSec'), int) for r in (prev, curr)):
            continue
        change = curr['CPUUsageNSec'] - prev['CPUUsageNSec']
        if delta > 0 and change >= 0:
            seconds += delta
            cpu += change / 1e9
    print(site, revision[:12], rows[0]['observed_at'], 'to', rows[-1]['observed_at'])
    print('  samples:', len(rows), 'failed:', len(failed), 'gaps > 6 min:', gaps,
          'service invocations:', len({r['InvocationID'] for r in rows if r.get('InvocationID')}))
    if memory and peaks:
        print(f'  mean memory: {statistics.mean(memory):.1f} MiB, service peak: {max(peaks):.1f} MiB')
    if seconds:
        print(f'  observed CPU: {cpu:.3f} seconds, {cpu * 100 / seconds:.4f}% of one core')
    # Each service invocation has its own cumulative counters. Include only
    # its latest sample, not the sum of every observation of that process.
    streams = {r['InvocationID']: r['streams'] for r in rows
               if r.get('InvocationID') and r.get('streams')}
    if streams:
        print('  peak streams:', max(s['sse_peak'] for s in streams.values()),
              'reconnects:', sum(s['sse_reconnects'] for s in streams.values()),
              'error retries:', sum(s['sse_error_retries'] for s in streams.values()),
              'rejected:', sum(s['sse_rejected'] for s in streams.values()))
    if failed:
        print('  first failed sample:', failed[0])
