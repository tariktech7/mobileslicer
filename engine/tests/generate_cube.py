#!/usr/bin/env python3
"""Erzeugt einen wasserdichten 20x20x20 mm ASCII-STL-Wuerfel."""
import sys

out_path = sys.argv[1] if len(sys.argv) > 1 else "cube20.stl"

# Eckpunkte 0..20 mm
v = [
    (0, 0, 0), (20, 0, 0), (20, 20, 0), (0, 20, 0),
    (0, 0, 20), (20, 0, 20), (20, 20, 20), (0, 20, 20),
]
faces = [
    # normal, i0, i1, i2
    ((0, 0, -1), 0, 2, 1), ((0, 0, -1), 0, 3, 2),
    ((0, 0, 1), 4, 5, 6), ((0, 0, 1), 4, 6, 7),
    ((0, -1, 0), 0, 1, 5), ((0, -1, 0), 0, 5, 4),
    ((1, 0, 0), 1, 2, 6), ((1, 0, 0), 1, 6, 5),
    ((0, 1, 0), 2, 3, 7), ((0, 1, 0), 2, 7, 6),
    ((-1, 0, 0), 3, 0, 4), ((-1, 0, 0), 3, 4, 7),
]

with open(out_path, "w", encoding="ascii") as f:
    f.write("solid cube20\n")
    for n, a, b, c in faces:
        f.write(f"  facet normal {n[0]} {n[1]} {n[2]}\n")
        f.write("    outer loop\n")
        for idx in (a, b, c):
            p = v[idx]
            f.write(f"      vertex {p[0]:.1f} {p[1]:.1f} {p[2]:.1f}\n")
        f.write("    endloop\n")
        f.write("  endfacet\n")
    f.write("endsolid cube20\n")
print(f"Wrote {out_path}")
