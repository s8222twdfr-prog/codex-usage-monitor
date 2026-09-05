#!/usr/bin/env python3
"""Summarize fixed native replay measurements; keep UI publication and displayed pixels distinct."""
import argparse, csv, hashlib, json, math, pathlib, statistics

p = argparse.ArgumentParser()
p.add_argument('candidate'); p.add_argument('baseline'); p.add_argument('output')
a = p.parse_args()

def percentile(values, fraction):
    return sorted(values)[min(len(values)-1, math.ceil(len(values)*fraction)-1)]

def cpu_seconds(value):
    parts = value.split(':')
    return sum(float(part)*60**i for i, part in enumerate(reversed(parts)))

def read_run(directory):
    root = pathlib.Path(directory)
    meta = json.loads((root/'run.json').read_text())
    complete = json.loads((root/'complete.json').read_text())
    ready = json.loads((root/'ready-verified.json').read_text())
    final = json.loads((root/'ready-state.json').read_text())
    assert not (root/'invalid.json').exists()
    assert complete['elapsed'] >= 1800 and ready['sessionCount'] == 700 and not ready['indexing']
    assert final['sessionCount'] == 700 and not final['indexing'] and final['total'] == complete['expected_final_total']
    rows = list(csv.DictReader((root/'samples.csv').open()))
    phases = {}
    for name in ['idle', 'replay', 'settle']:
        selected = [r for r in rows if r['phase'] == name]
        cpu = [float(r['cpu_percent']) for r in selected]
        rss = [float(r['rss_kib'])/1024 for r in selected]
        phases[name] = dict(samples=len(selected), duration_s=float(selected[-1]['elapsed_s'])-float(selected[0]['elapsed_s']),
            cpu_median=statistics.median(cpu), cpu_p95=percentile(cpu, .95),
            cpu_seconds=cpu_seconds(selected[-1]['cpu_time'])-cpu_seconds(selected[0]['cpu_time']),
            rss_mib_median=statistics.median(rss), rss_mib_first=rss[0], rss_mib_last=rss[-1], rss_mib_max=max(rss))
    writes = [dict(at_s=float(row['elapsed_s']), phase=row['phase'], resulting_index_bytes=int(row['index_bytes']))
              for previous, row in zip(rows, rows[1:]) if previous['index_mtime_ns'] != row['index_mtime_ns']]
    publications = [json.loads(line) for line in (root/'publications.jsonl').read_text().splitlines()]
    appends = [json.loads(line) for line in (root/'appends.jsonl').read_text().splitlines()]
    delays = []
    for event in appends:
        seen = next((r for r in publications if r['publishedAt'] >= event['at'] and r['total'] >= event['total']), None)
        assert seen, 'An appended cumulative value never reached the published snapshot'
        delays.append(seen['publishedAt'] - event['at'])
    fixture = json.loads((root/'fixture-manifest.json').read_text())
    inputs = {r['path']: r['sha256'] for r in fixture['files']}
    final_inputs = {r['path']: hashlib.sha256((root/'data'/r['path']).read_bytes()).hexdigest() for r in fixture['files']}
    binary = root/'Benchmark.app/Contents/MacOS/CodexMonitor'
    return dict(label=meta['label'], binary_sha256=hashlib.sha256(binary.read_bytes()).hexdigest(),
        elapsed_s=complete['elapsed'], samples=len(rows), ready=ready, final=final,
        rss_mib_median=statistics.median(float(r['rss_kib'])/1024 for r in rows), phases=phases,
        observed_index_replacements=writes,
        estimated_index_serialization_bytes=sum(r['resulting_index_bytes'] for r in writes),
        publication_delay_s=dict(count=len(delays), p95=percentile(delays, .95), maximum=max(delays)),
        warm_restart=meta.get('warm_restart', False), initial_inputs=inputs, final_inputs=final_inputs)

candidate, baseline = read_run(a.candidate), read_run(a.baseline)
assert candidate.pop('initial_inputs') == baseline.pop('initial_inputs'), 'Different initial raw files'
assert candidate.pop('final_inputs') == baseline.pop('final_inputs'), 'Different replayed event bytes'
result = dict(candidate=candidate, baseline=baseline, same_initial_and_final_raw_bytes=True,
    cpu_replay_reduction_percent=100*(1-candidate['phases']['replay']['cpu_seconds']/baseline['phases']['replay']['cpu_seconds']),
    rss_median_reduction_percent=100*(1-candidate['rss_mib_median']/baseline['rss_mib_median']),
    limitations=[
        'Publication is a main-actor snapshot timestamp, not a measured onscreen frame.',
        'Serialized index bytes are an estimate from atomic replacement sizes, not physical disk I/O.',
        'Only one paired run per setup; OS background load and memory reclamation affect RSS.',
        'Interactive window state could not be independently verified because the native UI connector timed out.'
    ])
pathlib.Path(a.output).write_text(json.dumps(result, indent=2, ensure_ascii=False)+'\n')
print(json.dumps({k:result[k] for k in ['same_initial_and_final_raw_bytes','cpu_replay_reduction_percent','rss_median_reduction_percent']}))
