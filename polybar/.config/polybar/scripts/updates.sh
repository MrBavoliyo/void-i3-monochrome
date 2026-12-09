#!/usr/bin/env bash
# Void updates counter: number of packages with pending updates
count=$(xbps-install -un 2>/dev/null | wc -l)
printf 'updates: %s' "$count"
