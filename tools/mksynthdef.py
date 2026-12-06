#!/usr/bin/env python3
"""Write test SynthDefs in SuperCollider's binary SCgf v2 format (no sclang needed).

bc_sine:  Out.ar(0, SinOsc.ar(\\freq.kr(440)) * \\amp.kr(0.1) ! 2)
Usage: mksynthdef.py <outdir>
"""
import os, struct, sys

def pstr(s):
    b = s.encode(); return struct.pack('>B', len(b)) + b

IR, KR, AR = 0, 1, 2

def synthdef(name, consts, params, ugens):
    """params: [(name, default)]; ugens: [(cls, rate, [(src, idx)], [out_rates], special)]
    src -1 = constant (idx into consts), else ugen index."""
    d = pstr(name)
    d += struct.pack('>i', len(consts)) + b''.join(struct.pack('>f', c) for c in consts)
    d += struct.pack('>i', len(params)) + b''.join(struct.pack('>f', v) for _, v in params)
    d += struct.pack('>i', len(params)) + b''.join(pstr(n) + struct.pack('>i', i) for i, (n, _) in enumerate(params))
    d += struct.pack('>i', len(ugens))
    for cls, rate, ins, outs, special in ugens:
        d += pstr(cls) + struct.pack('>biih', rate, len(ins), len(outs), special)
        d += b''.join(struct.pack('>ii', s, i) for s, i in ins)
        d += b''.join(struct.pack('>b', r) for r in outs)
    d += struct.pack('>h', 0)  # no variants
    return d

def file(defs):
    return b'SCgf' + struct.pack('>ih', 2, len(defs)) + b''.join(defs)

MUL = 2  # BinaryOpUGen special index for '*'
sine = synthdef('bc_sine', [0.0], [('freq', 440.0), ('amp', 0.1)], [
    ('Control', KR, [], [KR, KR], 0),                       # 0: freq, amp
    ('SinOsc', AR, [(0, 0), (-1, 0)], [AR], 0),             # 1: SinOsc.ar(freq, 0)
    ('BinaryOpUGen', AR, [(1, 0), (0, 1)], [AR], MUL),      # 2: * amp
    ('Out', AR, [(-1, 0), (2, 0), (2, 0)], [], 0),          # 3: Out.ar(0, [x, x])
])

out = sys.argv[1] if len(sys.argv) > 1 else '.'
os.makedirs(out, exist_ok=True)
with open(os.path.join(out, 'bc_sine.scsyndef'), 'wb') as f:
    f.write(file([sine]))
print('wrote', os.path.join(out, 'bc_sine.scsyndef'))
