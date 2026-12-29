#!/bin/sh
# Every wall at once, each in a process of its own.
cd "$(dirname "$0")" && rm -f out/isolation && ./build.sh && rm -f out/wall-*.txt
i=10
grep -o 'Wall(name: "[^"]*"' main.swift | sed 's/.*"\(.*\)"/\1/' > out/walls
while IFS= read -r wall; do ./out/isolation "$wall" > "out/wall-$i.txt" 2>&1 & i=$((i+1)); done < out/walls
wait
cat out/wall-*.txt
