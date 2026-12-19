"""Append one pair of systemd and TLS observations. Never open a demo session."""
import datetime
import json
import os
import pathlib
import subprocess
import time
import urllib.error
import urllib.request


def observe(name):
    record = dict(site=name, observed_at=datetime.datetime.now(datetime.timezone.utc).isoformat())
    properties = ('ActiveState', 'SubState', 'MainPID', 'InvocationID', 'Result',
                  'NRestarts', 'MemoryCurrent', 'MemoryPeak', 'MemorySwapCurrent',
                  'TasksCurrent', 'CPUUsageNSec', 'ActiveEnterTimestampMonotonic')
    try:
        state = subprocess.check_output(
            ['systemctl', 'show', name + '-site.service', '-p', ','.join(properties)],
            text=True, timeout=5)
        for line in state.splitlines():
            key, value = line.split('=', 1)
            record[key] = int(value) if value.isdecimal() and key != 'InvocationID' else value
        release = pathlib.Path('/opt', name + '-site', 'current').resolve(strict=True)
        record['revision'] = release.name.split('.')[0]
        record['release'] = release.name
    except (OSError, subprocess.SubprocessError) as exc:
        record['service_error'] = type(exc).__name__
    port = {'fluxion': 5310, 'kairos': 5311}[name]
    try:
        with urllib.request.urlopen(f'http://127.0.0.1:{port}/health', timeout=3) as response:
            status = json.load(response)
            record['streams'] = {key: value for key, value in status.items()
                                 if key.startswith('sse_') or key == 'sessions'}
    except (OSError, ValueError) as exc:
        record['stream_probe_error'] = type(exc).__name__
    started = time.monotonic()
    try:
        url = f'https://{name}.paren.works/static/fluxion.js'
        with urllib.request.urlopen(url, timeout=6) as response:
            record['http'] = response.status
            record['runtime_ok'] = (response.url == url and
                                    'javascript' in response.headers.get_content_type() and
                                    len(response.read(1024)) == 1024)
    except (OSError, urllib.error.URLError) as exc:
        record['http'] = getattr(exc, 'code', None)
        record['https_error'] = type(exc).__name__
    record['https_ms'] = round(1000 * (time.monotonic() - started))
    record['ok'] = (record.get('ActiveState') == 'active' and record.get('http') == 200
                    and bool(record.get('runtime_ok')) and 'sse_connections' in record.get('streams', {}))
    return record


if __name__ == '__main__':
    with (pathlib.Path(os.environ['STATE_DIRECTORY']) / 'samples.jsonl').open('a') as out:
        for site in ('fluxion', 'kairos'):
            line = json.dumps(observe(site), separators=(',', ':'))
            print(line, file=out, flush=True)
            print(line)
