"""Synthetic package bindings for the device-free policy tests."""
from pathlib import Path

MODULE = Path(__file__).resolve().parents[2] / 'modules/a4_adb_early'


def bound(name):
    script = (MODULE / name).read_text()
    for key, uid in {'ST': '11201', 'KO': '11202', 'RM': '11203', 'QA': '11204', 'DSP': '11205', 'GUARD': '11206'}.items():
        script = script.replace('@' + key + '@', uid)
    return script
