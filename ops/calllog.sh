#!/bin/bash
journalctl -u parley-call --since "-90min" --no-pager | grep -v "/health" | grep -iE "invite|accept|decline|end|ring|push|voip|apns|call |bridge" | cut -c1-240 | tail -60
