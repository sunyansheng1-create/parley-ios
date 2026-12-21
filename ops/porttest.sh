#!/bin/bash
for p in 80 443 8448 18443 7881 3478 5349; do
  if timeout 4 bash -c "</dev/tcp/47.74.40.93/$p" 2>/dev/null; then echo "tcp $p open"; else echo "tcp $p closed/filtered"; fi
done
