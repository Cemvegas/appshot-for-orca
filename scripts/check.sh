#!/bin/bash
# Hızlı test paketi: derleme + oturum/yeniden-deneme testleri. Pre-commit hook bunu çalıştırır.
set -euo pipefail
cd "$(dirname "$0")/.."
bash tests/run.sh --retry
node --test tests/worker.test.mjs
