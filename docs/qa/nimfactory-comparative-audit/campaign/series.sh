#!/bin/bash
set -eu
cd "$(dirname "$0")"
python3 live.py "$1" openai D1_pairs 2 3
python3 live.py "$1" openai D1_nim,D3_stock,D6_patch,D1_json,D2_python 1 2 3
python3 live.py "$1" openai D1_binary,D1_csv,D1_algo,D2_go,D2_nim,D2_node,D3_tasks 1
