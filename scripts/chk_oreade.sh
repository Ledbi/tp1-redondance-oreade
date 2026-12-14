#!/bin/bash
# Retourne 0 si le service repond localement, 1 sinon.
curl -sf --max-time 2 -o /dev/null http://127.0.0.1/health
