#!/bin/sh
cd "$(dirname "$0")/frontend" && echo "Open http://localhost:8080" && python3 -m http.server 8080
