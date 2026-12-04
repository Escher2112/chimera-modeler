#!/bin/sh
# Start the Chimera Modeler server. HOST=0.0.0.0 ./run.sh to reach it from other machines on a trusted network.
cd "$(dirname "$0")"
exec python3 serve.py --host "${HOST:-127.0.0.1}" --port "${PORT:-8830}" ${SCENES:+--scenes "$SCENES"}
