#!/bin/bash
set -euo pipefail

source_dir="$(cd "$(dirname "$0")" && pwd)"
experiments="$(cd "${MAIN_HUB_EXPERIMENTS:-$source_dir/../experiments}" && pwd)"
python="$experiments/.pixi/envs/hub/bin/python"
if [[ ! -x "$python" ]]; then
    printf '%s\n' 'Install the locked hub environment in the experiments checkout with pixi install -e hub --locked.' >&2
    exit 1
fi

export MAIN_HUB_EXPERIMENTS="$experiments"
export PYTHONPATH="$source_dir:$experiments${PYTHONPATH:+:$PYTHONPATH}"
export PYTHONDONTWRITEBYTECODE=1
exec "$python" -m unittest discover -s "$source_dir/tests" -v
