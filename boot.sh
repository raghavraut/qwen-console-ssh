#!/usr/bin/env bash
# Runs the one script, up.sh, with --loop by default.
exec bash "$(dirname "$0")/up.sh" "${@---loop}"
