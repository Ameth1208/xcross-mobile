#!/usr/bin/env python3
"""Restore relocatable-object semantics for xtool's archive-backed .o outputs."""
import os
from pathlib import Path
import shlex
import sys

arguments = sys.argv[1:]
objects = list(arguments)
for index, argument in enumerate(arguments[:-1]):
    if argument == '-filelist':
        filelist = Path(arguments[index + 1].split(',')[0])
        for line in filelist.read_text().splitlines():
            # ld filelists contain one path per line, optionally double quoted.
            candidate = line.strip()
            if candidate.startswith('"'):
                candidate = shlex.split(candidate)[0]
            objects.append(candidate)
force = []
seen = set()
for argument in objects:
    candidate = Path(argument)
    if candidate.suffix != '.o' or not candidate.is_file():
        continue
    with candidate.open('rb') as stream:
        archive = stream.read(8) == b'!<arch>\n'
    if archive and str(candidate.resolve()) not in seen:
        seen.add(str(candidate.resolve()))
        force.extend(['-force_load', str(candidate)])
linker = str(Path(__file__).resolve().parent / 'orig' / 'ld64.lld')
# Force archive-backed objects before processing their lazy filelist entries.
# This preserves actual exported code when building shared libraries.
os.execv(linker, [linker] + force + arguments)
