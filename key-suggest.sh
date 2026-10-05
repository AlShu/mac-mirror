#!/usr/bin/env bash

set -e

seeds=(
  "mac screen"
  "mac screen on"
  "view mac"
  "see mac"
  "remote mac"
  "mac from iphone"
  "screen from iphone"
  "mac local network"
  "mac screen local"
  "mac remote"
  "view computer screen"
  "computer screen on phone"
)

for seed in "${seeds[@]}"; do
    echo
    echo "=== $seed ==="

    encoded=$(python3 -c \
      "import urllib.parse; print(urllib.parse.quote('''$seed'''))")

    curl -s \
      "https://www.google.com/complete/search?client=firefox&q=$encoded" |
      python3 -c '
import sys, json

data = json.load(sys.stdin)

for x in data[1]:
    print("  " + x)
'
done

