#!/bin/bash
ss -ltnp | grep -E ':(8448|18443)\b' | cut -c1-150
grep -n -B2 -A8 'ports' /opt/matrix/docker-compose.yml | grep -E '8448|18443|443' | head
