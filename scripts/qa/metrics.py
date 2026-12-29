"""ReaderProbe columns are elapsed ms, footprint, RSS, peak RSS and cumulative CPU seconds."""
from collections import defaultdict
from statistics import median
import math

STAGES = {
    'index': 'cold_build warm_cache search_hits_x8 search_misses_x8 one_update switch_workspace switch_back',
    'text-1000': 'home_ready open_pdf thumbnail_fill thumbnail_revisit idle idle_end reader_open loaded page_jumps scroll zoom settled',
    'scan-100': 'home_ready idle idle_end reader_open loaded closed_5 closed_15 settled',
}


def parse(mode, output):
    rows = defaultdict(list)
    for line in output.splitlines():
        parts = line.split()
        if parts and parts[0] in STAGES[mode].split():
            values = list(map(float, parts[1:]))
            if len(values) != 5 or not all(math.isfinite(x) and x >= 0 for x in values):
                raise ValueError('bad metric')
            rows[parts[0]].append(values)
    if set(rows) != set(STAGES[mode].split()):
        raise ValueError('missing probe stage')
    result = {}
    for key, values in rows.items():
        if values[0][0]:
            result[key + '_ms'] = median(v[0] for v in values)
        if key in ('idle_end', 'loaded', 'settled', 'switch_back'):
            result[key + '_footprint'] = values[-1][1]
            result[key + '_rss'] = values[-1][2]
    final = rows['switch_back' if mode == 'index' else 'settled'][-1]
    result['peak_rss'] = final[3]
    result['cpu_s'] = final[4]
    if mode != 'index':
        result['idle_cpu_s'] = rows['idle_end'][0][4] - rows['idle'][0][4]
        held = next(line for line in output.splitlines() if line.startswith('weak_settled '))
        pdf, tabs, roots = map(int, held.split()[1:])
        if tabs or roots or pdf > 2 or 'controllers_after_window_close false false false' not in output:
            raise ValueError('retention after close')
        result['held_documents'] = pdf
    if mode == 'scan-100':
        if len(rows['reader_open']) != 15:
            raise ValueError('missing cycles')
        result['growth_bytes'] = max(0, rows['closed_15'][0][1] - rows['closed_5'][0][1])
    return {mode + '.' + k: v for k, v in result.items()}


def startup_sample(output):
    phases = {}
    for line in output.splitlines():
        parts = line.split()
        if parts and parts[0] in ('home_ready', 'appkit_start', 'reader_setup'):
            if len(parts) != 6 or parts[0] in phases:
                raise ValueError('bad startup stage')
            value = float(parts[1])
            if not math.isfinite(value) or value <= 0:
                raise ValueError('invalid startup duration')
            phases[parts[0]] = value
    if len(phases) != 3 or abs(phases['home_ready'] - phases['appkit_start'] - phases['reader_setup']) > .01:
        raise ValueError('incomplete startup timing')
    return phases


def summarize(values):
    result = dict(median=median(values), samples=values)
    if len(values) >= 20:
        result['p95'] = sorted(values)[math.ceil(len(values) * .95) - 1]
    return result


def compare(key, before, after):
    base = median(before)
    delta = median(after) - base
    noise = median(abs(x - base) for x in before)
    if key.endswith('_ms'):
        floor, fraction = 12, .40
    elif key.endswith('_s'):
        floor, fraction = .04, .35
    elif key == 'bundle_bytes':
        floor, fraction = 256 * 1024, .15
    elif key.endswith('held_documents'):
        floor, fraction = 1, 0
    else:
        floor, fraction = 16 * 1024 * 1024, .25
    # Never allow one extreme run to remove the regression ceiling.
    limit = max(floor, base * fraction, min(3 * noise, base * .8))
    nominal = max(floor, base * fraction)
    reasons = []
    if max(before) - min(before) > nominal:
        reasons.append('baseline_spread')
    if delta > limit:
        reasons.append('over_budget')
    elif delta > nominal:
        reasons.append('noise_adjusted')
    status = 'FAIL' if delta > limit else 'WARN' if reasons else 'PASS'
    return dict(baseline=summarize(before), candidate=summarize(after), delta=delta,
                mad=noise, allowed_delta=limit, nominal_delta=nominal, reasons=reasons, status=status)
